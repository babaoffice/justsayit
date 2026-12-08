import AppKit
import AVFoundation
import JSICore
import JSIEngine
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
  private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  private let hotkey = HotkeyMonitor()
  private let recorder = Recorder()
  private let overlay = Overlay()
  private let engine = EngineController()

  private var recording = false
  private var recordStart = Date()
  private var processing = false
  private var recent: [(text: String, lang: String?)] = []
  private var mode: Mode = Mode(rawValue: UserDefaults.standard.string(forKey: "mode") ?? "") ?? .spoken
  static let vocabURL = JSIPaths.supportDirectory.appendingPathComponent("vocab.txt")
  static let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.3.0"

  /// Termination signals the app handles itself (see `installSignalHandlers`); kept so the sources stay alive.
  private var signalSources: [DispatchSourceSignal] = []

  func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

  func applicationDidFinishLaunching(_ note: Notification) {
    PrivateFiles.tighten()
    installSignalHandlers()
    setIcon(recording: false)
    let menu = NSMenu()
    menu.delegate = self
    statusItem.menu = menu

    // Prompt for the permissions up front so the first dictation isn't the one that fails.
    AVCaptureDevice.requestAccess(for: .audio) { _ in }
    _ = Paster.isTrusted(prompt: true)
    if !CGPreflightListenEventAccess() { CGRequestListenEventAccess() }

    recorder.onLevel = { [weak self] l in DispatchQueue.main.async { self?.overlay.setLevel(l) } }
    recorder.onLimit = { [weak self] in DispatchQueue.main.async { self?.finishRecording() } }
    hotkey.onPress = { [weak self] in self?.beginRecording() }
    hotkey.onRelease = { [weak self] in self?.finishRecording() }
    hotkey.onCancel = { [weak self] in self?.cancelRecording() }
    hotkey.start()

    // Models first (check / download), then the in-process engine. The menu and overlay read the status from it.
    engine.start()
  }

  func applicationWillTerminate(_ note: Notification) {
    quit()
  }

  /// Quit (menu or ⌘Q) and SIGTERM / SIGHUP / SIGINT (logout, `kill`, Ctrl-C) all end here.
  /// First the pasteboard: if Quit lands in the 0.6 s between a paste and its restore, the dictated text must not
  /// stay on the clipboard, and the user's old clipboard must come back. Then stop listening and leave without
  /// exit()'s static destructors: llama.cpp's Metal device aborts there if the cleanup model is still loading (a
  /// crash report on Quit). Nothing else is on disk to flush: audio and transcripts exist only in memory, and the
  /// only setting (the mode) goes through UserDefaults.
  private func quit() -> Never {
    Paster.restorePending()
    hotkey.stop()
    UserDefaults.standard.synchronize()
    _exit(0)
  }

  private func installSignalHandlers() {
    for sig in [SIGTERM, SIGHUP, SIGINT] {
      signal(sig, SIG_IGN)   // hand the signal to the dispatch source instead of the default "die now"
      let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
      src.setEventHandler { [weak self] in
        MainActor.assumeIsolated { self?.quit() ?? _exit(0) }
      }
      src.resume()
      signalSources.append(src)
    }
  }

  // MARK: push-to-talk

  private func beginRecording() {
    guard !recording, !processing else { return }
    if let why = engine.notReadyMessage {   // models still downloading / loading
      overlay.showError(why)
      return
    }
    guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
      AVCaptureDevice.requestAccess(for: .audio) { _ in }
      overlay.showError("Allow Microphone in System Settings")
      return
    }
    do { try recorder.start() } catch {
      overlay.showError("Mic error: \(error.localizedDescription)")
      return
    }
    recording = true
    recordStart = Date()
    setIcon(recording: true)
    overlay.showListening()
  }

  private func cancelRecording() {
    guard recording else { return }
    recording = false
    recorder.cancel()
    setIcon(recording: false)
    overlay.hide()
  }

  private func finishRecording() {
    guard recording else { return }
    recording = false
    setIcon(recording: false)
    let held = Date().timeIntervalSince(recordStart)
    let samples = recorder.stop()
    if held < 0.3 || samples.isEmpty { overlay.hide(); return }
    processing = true
    overlay.showProcessing()
    let mode = self.mode
    Task {
      do {
        let r = try await engine.transcribe(samples, mode: mode)
        deliver(r.text, lang: r.lang)
      } catch {
        processing = false
        overlay.showError("Failed: \(error.localizedDescription)")
      }
    }
  }

  private func deliver(_ text: String, lang: String?) {
    processing = false
    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty else { overlay.showNotice("No speech heard"); return }
    recent.insert((clean, lang), at: 0)   // memory only, never written to disk; gone when the app quits
    if recent.count > 10 { recent.removeLast() }
    if Paster.paste(clean) {
      overlay.hide()
    } else {
      overlay.showError("Copied – allow Accessibility to auto-paste")
    }
  }

  // MARK: menu

  private func setIcon(recording: Bool) {
    guard let button = statusItem.button else { return }
    let name = recording ? "waveform.circle.fill" : "waveform"
    var img = NSImage(systemSymbolName: name, accessibilityDescription: "JustSayIt")
    if recording {
      img = img?.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [.systemRed]))
      img?.isTemplate = false
    } else {
      img?.isTemplate = true
    }
    button.image = img
  }

  func menuWillOpen(_ menu: NSMenu) {
    menu.removeAllItems()
    let status = NSMenuItem(title: engine.statusText(mode: mode), action: nil, keyEquivalent: "")
    status.isEnabled = false
    menu.addItem(status)
    menu.addItem(.separator())

    let modeItem = NSMenuItem(title: "Mode", action: nil, keyEquivalent: "")
    let sub = NSMenu()
    for (m, title) in [(Mode.spoken, "Spoken (口語)"), (.written, "Written (書面語)"), (.raw, "Raw (no cleanup)")] {
      let it = NSMenuItem(title: title, action: #selector(pickMode(_:)), keyEquivalent: "")
      it.target = self
      it.representedObject = m.rawValue
      it.state = (m == mode) ? .on : .off
      sub.addItem(it)
    }
    modeItem.submenu = sub
    menu.addItem(modeItem)

    let vocab = NSMenuItem(title: "Edit Vocabulary…", action: #selector(editVocab), keyEquivalent: "")
    vocab.target = self
    menu.addItem(vocab)

    let recentItem = NSMenuItem(title: "Recent", action: nil, keyEquivalent: "")
    let rsub = NSMenu()
    if recent.isEmpty {
      let none = NSMenuItem(title: "Nothing yet", action: nil, keyEquivalent: "")
      none.isEnabled = false
      rsub.addItem(none)
    }
    for (text, lang) in recent {
      let one = text.replacingOccurrences(of: "\n", with: " ")
      let title = flagEmoji(for: lang) + " " + (one.count > 50 ? String(one.prefix(50)) + "…" : one)
      let it = NSMenuItem(title: title, action: #selector(copyRecent(_:)), keyEquivalent: "")
      it.target = self
      it.representedObject = text
      rsub.addItem(it)
    }
    if !recent.isEmpty {
      rsub.addItem(.separator())
      let clear = NSMenuItem(title: "Clear Recent", action: #selector(clearRecent), keyEquivalent: "")
      clear.target = self
      rsub.addItem(clear)
    }
    recentItem.submenu = rsub
    menu.addItem(recentItem)

    menu.addItem(.separator())
    let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
    login.target = self
    login.state = SMAppService.mainApp.status == .enabled ? .on : .off
    menu.addItem(login)
    menu.addItem(.separator())
    let about = NSMenuItem(title: "About JustSayIt \(Self.version)", action: #selector(showAbout), keyEquivalent: "")
    about.target = self
    menu.addItem(about)
    menu.addItem(NSMenuItem(title: "Quit JustSayIt", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
  }

  @objc private func pickMode(_ sender: NSMenuItem) {
    guard let raw = sender.representedObject as? String, let m = Mode(rawValue: raw) else { return }
    mode = m
    UserDefaults.standard.set(raw, forKey: "mode")
  }

  @objc private func editVocab() {
    _ = try? Vocabulary.load()   // creates the private folder and vocab.txt (with a few starter words) if missing
    let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
    NSWorkspace.shared.open([Self.vocabURL], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
  }

  @objc private func clearRecent() { recent.removeAll() }

  @objc private func copyRecent(_ sender: NSMenuItem) {
    if let t = sender.representedObject as? String { Paster.copy(t) }
  }

  @objc private func showAbout() {
    NSApp.activate(ignoringOtherApps: true)
    let credits = NSAttributedString(
      string: "Hold Right Option, speak, release. Everything runs on this Mac, offline once the models are downloaded.",
      attributes: [.font: NSFont.systemFont(ofSize: 11)])
    NSApp.orderFrontStandardAboutPanel(options: [
      .applicationName: "JustSayIt",
      .applicationVersion: Self.version,
      .version: "",
      .credits: credits,
    ])
  }

  @objc private func toggleLogin() {
    do {
      if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
      else { try SMAppService.mainApp.register() }
    } catch {
      NSLog("JustSayIt: launch at login failed: \(error)")
    }
  }
}
