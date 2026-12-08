import AppKit
import AVFoundation
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
  private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  private let hotkey = HotkeyMonitor()
  private let recorder = Recorder()
  private let overlay = Overlay()
  private let engine = EngineManager()

  private var health: Health?
  private var recording = false
  private var recordStart = Date()
  private var processing = false
  private var recent: [(text: String, lang: String?)] = []
  private var mode: EngineManager.Mode = EngineManager.Mode(rawValue: UserDefaults.standard.string(forKey: "mode") ?? "") ?? .spoken
  private var pollTimer: Timer?

  static let vocabURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/JustSayIt/vocab.txt")

  func applicationDidFinishLaunching(_ note: Notification) {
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

    Task { await pollHealth() }
    pollTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
      Task { await self?.pollHealth() }
    }
  }

  func applicationWillTerminate(_ note: Notification) { engine.stop() }

  // MARK: engine status

  private func pollHealth() async {
    let h = await EngineManager.health()
    await MainActor.run {
      health = h
      if h == nil { engine.startIfNeeded() }
    }
  }

  private var statusText: String {
    guard let h = health else { return engine.isChildRunning ? "Starting…" : "Engine not running" }
    if let why = h.notReadyMessage { return why }
    if !h.llm && mode != .raw { return "Ready – cleanup loading" }
    return "Ready"
  }

  // MARK: push-to-talk

  private func beginRecording() {
    guard !recording, !processing else { return }
    if let why = health?.notReadyMessage {   // models still downloading / engine still starting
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
    let wav = recorder.stop()
    if held < 0.3 { overlay.hide(); return }
    guard health != nil else { overlay.showError("Engine not running – see menu"); return }
    processing = true
    overlay.showProcessing()
    let mode = self.mode
    Task {
      do {
        let r = try await EngineManager.transcribe(wav: wav, mode: mode)
        await MainActor.run { self.deliver(r.text, lang: r.lang) }
      } catch {
        await MainActor.run {
          self.processing = false
          self.overlay.showError("Failed: \(error.localizedDescription)")
        }
      }
    }
  }

  private func deliver(_ text: String, lang: String?) {
    processing = false
    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty else { overlay.showError("Didn't catch that"); return }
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
    let status = NSMenuItem(title: statusText, action: nil, keyEquivalent: "")
    status.isEnabled = false
    menu.addItem(status)
    menu.addItem(.separator())

    let modeItem = NSMenuItem(title: "Mode", action: nil, keyEquivalent: "")
    let sub = NSMenu()
    for (m, title) in [(EngineManager.Mode.spoken, "Spoken (口語)"), (.written, "Written (書面語)"), (.raw, "Raw (no cleanup)")] {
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
    let log = NSMenuItem(title: "Open Engine Log", action: #selector(openLog), keyEquivalent: "")
    log.target = self
    menu.addItem(log)
    let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
    login.target = self
    login.state = SMAppService.mainApp.status == .enabled ? .on : .off
    menu.addItem(login)
    menu.addItem(.separator())
    menu.addItem(NSMenuItem(title: "Quit JustSayIt", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
  }

  @objc private func pickMode(_ sender: NSMenuItem) {
    guard let raw = sender.representedObject as? String, let m = EngineManager.Mode(rawValue: raw) else { return }
    mode = m
    UserDefaults.standard.set(raw, forKey: "mode")
  }

  @objc private func editVocab() {
    let fm = FileManager.default
    EngineManager.makePrivateDir(Self.vocabURL.deletingLastPathComponent())
    if !fm.fileExists(atPath: Self.vocabURL.path) {
      fm.createFile(atPath: Self.vocabURL.path, contents: Data(), attributes: [.posixPermissions: 0o600])
    }
    let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
    NSWorkspace.shared.open([Self.vocabURL], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
  }

  @objc private func clearRecent() { recent.removeAll() }

  @objc private func copyRecent(_ sender: NSMenuItem) {
    if let t = sender.representedObject as? String { Paster.copy(t) }
  }

  @objc private func openLog() {
    EngineManager.prepareLog()
    NSWorkspace.shared.open(EngineManager.logURL)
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
