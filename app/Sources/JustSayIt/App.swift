import AppKit
import AVFoundation
import JSICore
import JSIEngine
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
  private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  private let hotkey = HotkeyMonitor()
  private let escape = EscapeMonitor()
  private let recorder = Recorder()
  private let overlay = Overlay()
  private let card = ResultCard()
  private let engine = EngineController()
  private let carbon = CarbonHotkey()
  private let keySettings = HotkeySettings.shared
  private let modeModel = ModeModel.shared
  /// Computed on purpose: `HistoryStore.shared` reads history.json when first touched, and `--preview-ui` must never
  /// touch it (it returns from `applicationDidFinishLaunching` before anything here is used).
  private var history: HistoryStore { HistoryStore.shared }

  private var machine = DictationStateMachine()
  private var recordStart = Date()
  /// The start ding played for this recording (so the stop sound plays and the ding is blanked from the audio).
  private var startCuePlayed = false
  /// Bumped when a result is no longer wanted (Esc while analysing), so a late result is dropped.
  private var generation = 0
  /// The running dictation (upload and recognition). Esc cancels it, which also stops a cloud upload.
  private var analysisTask: Task<Void, Never>?
  private var levelTimer: Timer?
  private var lastLevel: Float = 0
  private var staleTicks = 0
  private var mode: Mode { modeModel.mode }
  static let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.3.0"
  /// How long the last recording was, kept for the stats.
  private var lastRecordingSeconds = 0.0
  static let showCardKey = "showResultCard"

  private var showResultCard: Bool { UserDefaults.standard.bool(forKey: Self.showCardKey) }

  /// `--preview-ui`: shows every overlay state, the card and the window with fake data; no hotkey, no engine, no permissions.
  private let preview = PreviewOptions.parse(CommandLine.arguments)
  private var previewRunner: PreviewRunner?

  /// Termination signals the app handles itself (see `installSignalHandlers`); kept so the sources stay alive.
  private var signalSources: [DispatchSourceSignal] = []
  private var quitting = false
  /// True once the diagnostics (log file, crash reports) were started: only a real launch does that, never the preview.
  private var diagStarted = false

  func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

  func applicationDidFinishLaunching(_ note: Notification) {
    UserDefaults.standard.register(defaults: [Self.showCardKey: true])
    // Shutdown / restart / logout: no "Quit?" dialog (it would hold the system up).
    NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.systemIsShuttingDown = true }
    }
    installMainMenu()
    escape.onEscape = { [weak self] in self?.escapePressed() }
    card.onVisibilityChange = { [weak self] in self?.refreshEscapeMonitor() }

    if AppUpdater.isUpdateTestCopy {
      // The update-test copy (bundle ID ...updatetest) only runs Sparkle: no engine, hotkey, history or permissions.
      NSStatusBar.system.removeStatusItem(statusItem)
      AppUpdater.shared.start()
      return
    }

    if let preview {
      NSStatusBar.system.removeStatusItem(statusItem)
      NSApp.appearance = preview.appearance
      previewRunner = PreviewRunner(options: preview, overlay: overlay, card: card)
      previewRunner?.start()
      return
    }

    // A new install gets the first-run tour (Onboarding.swift), which asks for the permissions in order; decided before
    // Sparkle starts (it saves a "launched before" mark of its own on its first start).
    let showTour = OnboardingRules.shouldShow(.standard)
    PrivateFiles.tighten()
    startDiagnostics()
    installSignalHandlers()
    setIcon(recording: false)
    let menu = NSMenu()
    menu.delegate = self
    statusItem.menu = menu

    // Prompt for the permissions up front so the first dictation isn't the one that fails (the first-run tour does it itself).
    if !showTour {
      AVCaptureDevice.requestAccess(for: .audio) { _ in }
      _ = Paster.isTrusted(prompt: true)
    }

    recorder.onLimit = { [weak self] in DispatchQueue.main.async { self?.dispatch(.limitReached) } }
    hotkey.onPress = { [weak self] in self?.dispatch(.keyDown) }
    hotkey.onRelease = { [weak self] in self?.dispatch(.keyUp) }
    // Another key or modifier while the (single) dictation key is held. Deferred one turn so an Esc that arrives with
    // it is seen first ("Cancelled") instead of being taken as a shortcut.
    hotkey.onCancel = { [weak self] in DispatchQueue.main.async { self?.dispatch(.otherKey) } }
    carbon.onPress = { [weak self] in self?.dispatch(.keyDown) }
    carbon.onRelease = { [weak self] in self?.dispatch(.keyUp) }
    KeySounds.shared.prepare()
    keySettings.apply = { [weak self] key in self?.applyKey(key) }
    keySettings.onRecordingChange = { [weak self] recording in
      // While the settings page records a new shortcut, no dictation key may fire.
      guard let self else { return }
      if recording { self.hotkey.stop(); self.carbon.unregister() } else { _ = self.applyKey(self.keySettings.key) }
    }
    if let err = applyKey(keySettings.key) {   // a saved custom shortcut that the system now refuses
      NSLog("JustSayIt: dictation key unavailable (\(err)); using Right Option")
      DiagnosticsLog.shared.error(.hotkey, "the saved dictation shortcut was refused by macOS, using Right Option", code: "shortcut-refused")
      keySettings.select(.default)
    }

    // Models first (check / download), then the in-process engine. The menu and overlay read the status from it.
    engine.currentMode = mode
    modeModel.onChange = { [weak self] m in self?.engine.prewarm(mode: m) }   // read the new mode's prompts into the model now
    AppBridge.status = { [weak self] in
      guard let self else { return ("", false) }
      return (self.engine.statusText(mode: self.mode), self.engine.notReadyMessage == nil)
    }
    AppBridge.transcribe = { [weak self] samples, mode, languages in
      guard let self else { throw CancellationError() }
      return try await self.engine.transcribe(samples, mode: mode, languages: languages)
    }
    engine.start()
    AppUpdater.shared.start()   // Sparkle: the daily check starts here (not in the preview, which must stay offline)
    LicenseRefresher.shared.start()   // a subscription licence near its end is renewed quietly (never without a saved licence)
    Task { await NewsStore.shared.refreshIfDue() }   // the news feed, at most once a day, silent on any failure
    if showTour { MainWindowController.shared.show() }
    BackgroundAgent.setUpOnce()   // Run in background: on once per Mac, old "Launch at login" moved over
    ImprovementProgram.shared.start()   // the Improvement Program: only does anything when this Mac has joined
  }

  /// `justsayit://license?key=…` (the "Open in JustSayIt" button on the page shown after buying) saves the licence.
  /// Other URLs, the preview and the update-test copy are ignored. The key is never logged.
  func application(_ application: NSApplication, open urls: [URL]) {
    guard preview == nil, !AppUpdater.isUpdateTestCopy else { return }
    for url in urls {
      if ImproveLink.isImproveLink(url) { ImproveActivation.handle(link: url); continue }   // justsayit://improve?code=…
      guard let key = License.key(fromURL: url), key.utf8.count <= License.maxLength else { continue }
      LicenceActivation.handle(link: key)
    }
  }

  /// Makes `key` the live dictation key (no restart). Returns a sentence when the system refuses it.
  private func applyKey(_ key: DictationKey) -> String? {
    if machine.phase != .idle { dispatch(.escape) }   // a running dictation ends before the key changes
    hotkey.stop()
    carbon.unregister()
    overlay.setKey(key)
    switch key {
    case .modifier(let m):
      // Only a modifier key is read through the global monitor, which needs Input Monitoring. A custom shortcut goes
      // through Carbon and needs no permission, so it never triggers the prompt.
      if !CGPreflightListenEventAccess() { CGRequestListenEventAccess() }
      hotkey.key = m
      hotkey.start()
    case .custom(let code, let mods):
      guard carbon.register(keyCode: code, mods: mods) else {
        return "macOS did not accept \(key.symbol): another app may already use it. Pick another combination."
      }
    }
    return nil
  }

  /// Opening the app again (Finder, Launchpad, Spotlight) shows the window (Home, with the latest results).
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if preview == nil { MainWindowController.shared.show() }
    return true
  }

  /// The app lives in the menu bar: closing the window (⌘W, the red button) must never end it.
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

  /// The user's own Quit (⌘Q, the menu item, the Dock) asks first; Sparkle's relaunch and logout / restart / shutdown do not
  /// (see `QuitPolicy`). SIGTERM / SIGHUP / SIGINT never come here: they go straight to `beginQuit`.
  /// Whatever is confirmed is handled by `beginQuit`, which leaves with `exit(0)` once the engine is released.
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if quitting { return .terminateCancel }   // already on the way out
    let reason: QuitReason = systemIsShuttingDown ? .system : Self.currentQuitReason()
    if QuitPolicy.shouldPrompt(reason: reason, updating: AppUpdater.isInstallingUpdate) {
      guard !confirmingQuit, confirmQuit() else { return .terminateCancel }
    }
    beginQuit()
    return .terminateCancel
  }

  /// Set by NSWorkspace when the Mac is about to power off (shut down, restart, logout with apps closing).
  private var systemIsShuttingDown = false
  private var confirmingQuit = false

  /// The reason in the Apple event that triggered this terminate, if the system sent one.
  private static func currentQuitReason() -> QuitReason {
    guard let event = NSAppleEventManager.shared().currentAppleEvent,
          event.eventClass == AEEventClass(kCoreEventClass), event.eventID == AEEventID(kAEQuitApplication) else { return .user }
    let key = AEKeyword(kAEQuitReason)
    guard let d = event.paramDescriptor(forKeyword: key) ?? event.attributeDescriptor(forKeyword: key) else { return .user }
    return QuitReason(appleEventReason: d.enumCodeValue != 0 ? d.enumCodeValue : d.typeCodeValue)
  }

  /// "Quit JustSayIt?" with Quit (destructive) and Cancel (default, Esc). A second ⌘Q within 1.5 s of the first, while
  /// the alert is up, also confirms. Brings the app forward first: it is a menu-bar app and the alert would open behind.
  private func confirmQuit() -> Bool {
    confirmingQuit = true
    defer { confirmingQuit = false }
    NSApp.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = "Quit JustSayIt?"
    alert.informativeText = "Your dictation key will stop working until you open JustSayIt again."
    alert.addButton(withTitle: "Cancel")   // the first button is the default (Return); AppKit also gives a "Cancel" button Esc
    alert.addButton(withTitle: "Quit").hasDestructiveAction = true
    let firstPress = Date()
    let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      let isCmdQ = event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command && event.charactersIgnoringModifiers?.lowercased() == "q"
      guard isCmdQ else { return event }
      if !event.isARepeat, QuitPolicy.isDoubleQuit(firstPress: firstPress, now: Date()) { NSApp.stopModal(withCode: .alertSecondButtonReturn) }
      return nil   // the ⌘Q that opened the alert never re-opens it; a late one does nothing
    }
    defer { if let monitor { NSEvent.removeMonitor(monitor) } }
    return alert.runModal() == .alertSecondButtonReturn
  }

  /// Quit (menu or ⌘Q) and SIGTERM / SIGHUP / SIGINT (logout, `kill`, Ctrl-C) all end here.
  /// First the pasteboard: if Quit lands in the 0.6 s between a paste and its restore, the dictated text must not
  /// stay on the clipboard, and the user's old clipboard must come back. Then stop listening, release the models
  /// (`engine.shutdown()`: llama.cpp and whisper.cpp assert in their static destructors if `exit()` runs while a
  /// model is alive or half loaded) and `exit(0)`. A watchdog leaves with `_exit(0)` if that takes over 10 s.
  /// Nothing else is on disk to flush: audio and transcripts exist only in memory, and the only settings (the mode,
  /// the card switch) go through UserDefaults.
  private func beginQuit() {
    guard !quitting else { return }
    quitting = true
    if diagStarted { DiagnosticsCenter.shared.markCleanExit() }   // the "ended with a normal quit" mark, before the process leaves
    Paster.restorePending()
    Paster.clearPendingCopy()   // a text copied from the card / menu does not outlive the app
    hotkey.stop()
    carbon.unregister()
    escape.stop()
    levelTimer?.invalidate()
    recorder.cancel()
    UserDefaults.standard.synchronize()
    if preview == nil {   // the preview never touches the real history / stats files
      HistoryStore.shared.flush()   // the files are written; nothing is half done when the process leaves
      StatsStore.shared.flush()
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 10) { _exit(0) }
    analysisTask?.cancel()
    Task {
      await engine.shutdown()
      exit(0)
    }
  }

  private func installSignalHandlers() {
    for sig in [SIGTERM, SIGHUP, SIGINT] {
      signal(sig, SIG_IGN)   // hand the signal to the dispatch source instead of the default "die now"
      let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
      src.setEventHandler { [weak self] in
        MainActor.assumeIsolated { if let self { self.beginQuit() } else { _exit(0) } }
      }
      src.resume()
      signalSources.append(src)
    }
  }

  /// A minimal main menu: with it ⌘C / ⌘V / ⌘A / ⌘W / ⌘Q work in the window while the app is in front.
  private func installMainMenu() {
    let main = NSMenu()
    func submenu(_ title: String, _ items: [NSMenuItem]) {
      let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
      let m = NSMenu(title: title)
      items.forEach(m.addItem)
      holder.submenu = m
      main.addItem(holder)
    }
    var appItems: [NSMenuItem] = []
    if AppUpdater.isConfigured {
      let updates = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
      updates.target = self
      appItems += [updates, .separator()]
    }
    submenu("JustSayIt", appItems + [
      NSMenuItem(title: "Hide JustSayIt", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"),
      .separator(),
      NSMenuItem(title: "Quit JustSayIt…", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"),
    ])
    submenu("Edit", [
      NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"),
      .separator(),
      NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"),
      NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"),
      NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"),
      NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"),
    ])
    submenu("Window", [
      NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"),
      NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"),
    ])
    let report = NSMenuItem(title: "Report a Problem…", action: #selector(reportProblem), keyEquivalent: "")
    report.target = self
    submenu("Help", [report])
    NSApp.mainMenu = main
    NSApp.helpMenu = main.items.last?.submenu
  }

  // MARK: dictation

  /// Every key event goes through the state machine; what it answers is done here.
  private func dispatch(_ input: DictationStateMachine.Input) {
    let now = ProcessInfo.processInfo.systemUptime
    // A new press needs the models and the microphone; check before the machine starts "recording".
    if input == .keyDown, machine.phase == .idle {
      guard canStart() else { return }
      card.hide()
      machine.style = keySettings.recordingStyle   // the style is read once per recording
    }
    guard let action = machine.handle(input, at: now) else { refreshEscapeMonitor(); return }
    switch action {
    case .startRecording: startRecording()
    case .enterHandsFree: overlay.setHandsFree()
    case .finish: finishRecording()
    case .cancelQuietly: abortRecording(message: false)
    case .cancelRecording: abortRecording(message: true)
    case .cancelAnalysis:
      generation += 1
      analysisTask?.cancel()
      analysisTask = nil
      overlay.showCancelled()
    }
    refreshEscapeMonitor()
  }

  private func canStart() -> Bool {
    if let why = engine.notReadyMessage {   // models still downloading / loading
      overlay.showError(why)
      return false
    }
    guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
      DiagnosticsLog.shared.warn(.permissions, "dictation key pressed without microphone permission")
      AVCaptureDevice.requestAccess(for: .audio) { _ in }
      overlay.showError("Allow Microphone in System Settings")
      return false
    }
    return true
  }

  private func startRecording() {
    do { try recorder.start() } catch {
      DiagnosticsLog.shared.error(.engine, "the microphone could not be started", error: error)
      machine.reset()
      overlay.showError("Mic error: \(error.localizedDescription)")
      return
    }
    startCuePlayed = keySettings.keySounds
    if startCuePlayed { KeySounds.shared.playStart() }
    recordStart = Date()
    lastLevel = 0
    staleTicks = 0
    setIcon(recording: true)
    overlay.showRecording()
    if machine.style == .tap { overlay.setHandsFree() }   // tap mode: the hint says "Tap ⌥ to finish" from the start
    levelTimer?.invalidate()
    // About 30 times a second: the real level of the microphone into the bars, and the elapsed time.
    levelTimer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.levelTick() }
    }
    RunLoop.main.add(levelTimer!, forMode: .common)
  }

  private func levelTick() {
    let levels = recorder.drainLevels()
    let target: Float
    if let peak = levels.max() {
      lastLevel = peak; staleTicks = 0; target = peak
    } else {
      staleTicks += 1                       // no new audio this tick: hold briefly, then fall to silence
      target = staleTicks > 3 ? 0 : lastLevel
    }
    overlay.push(level: target, elapsed: Int(recorder.seconds))
  }

  private func stopLevelTimer() {
    levelTimer?.invalidate()
    levelTimer = nil
  }

  private func abortRecording(message: Bool) {
    stopLevelTimer()
    recorder.cancel()
    if startCuePlayed { KeySounds.shared.cancel() }
    setIcon(recording: false)
    if message { overlay.showCancelled() } else { overlay.hide() }
  }

  private func finishRecording() {
    stopLevelTimer()
    setIcon(recording: false)
    var samples = recorder.stop()
    if startCuePlayed {
      KeySounds.shared.playStop()
      // The start ding played while the microphone was on: blank it so it is not heard as speech.
      for i in 0..<min(KeySounds.leadSamples16k, samples.count) { samples[i] = 0 }
    }
    lastRecordingSeconds = Double(samples.count) / 16000
    guard samples.count >= 4800 else {   // under 0.3 s of audio
      machine.reset()
      samples.isEmpty ? overlay.hide() : overlay.showNotice("No speech heard")
      return
    }
    overlay.showAnalysing()
    let mode = self.mode
    let gen = generation
    analysisTask = Task {
      do {
        let r = try await engine.transcribe(samples, mode: mode)
        guard gen == generation else { return }   // cancelled with Esc meanwhile: drop it
        deliver(r.text, lang: r.lang, mode: mode, speechSeconds: r.speechSeconds, samples: samples,
                improve: ImproveCapture(raw: r.raw, usedCloud: r.usedCloudSpeech || r.usedCloudCleanup))
        // A cloud step failed and this Mac did it instead: say so, short ("Cloud failed: timed out. Used this Mac.").
        if !r.cloudNote.isEmpty, !r.text.isEmpty { overlay.showError(r.cloudNote) }
      } catch {
        guard gen == generation, !(error is CancellationError) else { return }
        DiagnosticsLog.shared.error(.engine, "a dictation failed", error: error)
        machine.reset()
        refreshEscapeMonitor()
        overlay.showError("Failed: \(error.localizedDescription)")
      }
    }
  }

  private func deliver(_ text: String, lang: String?, mode: Mode, speechSeconds: Double, samples: [Float], improve: ImproveCapture? = nil) {
    machine.reset()
    refreshEscapeMonitor()
    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty else { overlay.showNotice("No speech heard"); return }
    // Straight into the focused text box; the app in front keeps the keyboard focus (nothing here activates this app).
    // Pasting comes first: the history only gets the text once we know where it went.
    let outcome = Paster.paste(clean)
    // The daily numbers (counts only, no text). The engine's speech time (what the VAD found) when it has one.
    let now = Date()
    StatsStore.shared.record(words: WordCount.count(clean), speechSeconds: speechSeconds > 0 ? speechSeconds : lastRecordingSeconds, date: now)
    if outcome == .secureField {
      // A password field: nothing pasted, nothing saved in the history, no card that would show the text.
      overlay.showNotice("Password field: nothing pasted")
      refreshEscapeMonitor()
      return
    }
    // History (kept as the user's retention setting says).
    let historyId = history.add(text: clean, lang: lang, mode: mode.rawValue, speechSeconds: speechSeconds > 0 ? speechSeconds : lastRecordingSeconds, date: now)
    if let historyId { history.attachRecording(samples: samples, to: historyId)   // the audio, kept as long as this row (Settings: Keep recordings)
      ImprovementProgram.shared.noteDictation(id: historyId, text: clean, capture: improve, plan: ModelConfig.shared.effectivePlan)   // queued only when joined and not paused
    }
    switch outcome {
    case .pasted:
      overlay.showSuccess()
      if showResultCard { card.show(text: clean, lang: lang, mode: mode.rawValue, kind: .pasted) }
    case .noTarget:
      overlay.hide()
      card.show(text: clean, lang: lang, mode: mode.rawValue, kind: .notPasted(reason: "No text box is selected"))
    case .noAccessibility:
      DiagnosticsLog.shared.warn(.permissions, "a result was not pasted: accessibility is not allowed")
      overlay.hide()
      card.show(text: clean, lang: lang, mode: mode.rawValue, kind: .notPasted(reason: "Allow Accessibility to paste"))
    case .secureField:
      break   // handled above
    }
    refreshEscapeMonitor()
  }

  // MARK: Esc

  /// The Esc listener runs only while a dictation is recording or analysing, or a "Not pasted" card is on screen.
  private func refreshEscapeMonitor() {
    let needed = machine.phase != .idle || card.isStickyVisible
    if needed { escape.start() } else { escape.stop() }
  }

  private func escapePressed() {
    if machine.phase != .idle { dispatch(.escape) }          // recording / analysing: cancel it
    else if card.isStickyVisible { card.hide() }              // otherwise Esc closes the "Not pasted" card
  }

  // MARK: menu

  private func setIcon(recording: Bool) {
    guard let button = statusItem.button else { return }
    if recording {
      let img = NSImage(systemSymbolName: "waveform.circle.fill", accessibilityDescription: "JustSayIt")?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [.systemRed]))
      img?.isTemplate = false
      button.image = img
    } else if let img = Bundle.main.image(forResource: "MenuBarTemplate") {   // the app's own glyph (Contents/Resources)
      img.size = NSSize(width: 18, height: 18)
      img.isTemplate = true
      button.image = img
    } else {   // running from .build without the bundle
      let img = NSImage(systemSymbolName: "waveform", accessibilityDescription: "JustSayIt")
      img?.isTemplate = true
      button.image = img
    }
  }

  func menuWillOpen(_ menu: NSMenu) {
    history.pruneExpired()   // old results are gone before the menu lists them
    menu.removeAllItems()
    // The very top: the last result (click = copy all of it), so a result that was not pasted is one click away.
    let latest = history.latest(1).first
    if let latest {
      let one = latest.text.split(whereSeparator: \.isNewline).joined(separator: " ")
      let title = flagEmoji(for: latest.lang) + " " + (one.count > 40 ? String(one.prefix(40)) + "…" : one)
      let top = NSMenuItem(title: title, action: #selector(copyRecent(_:)), keyEquivalent: "")
      top.target = self
      top.representedObject = latest.text
      top.toolTip = "Copy the last result"
      menu.addItem(top)
    } else {
      let none = NSMenuItem(title: "No results yet", action: nil, keyEquivalent: "")
      none.isEnabled = false
      menu.addItem(none)
    }
    menu.addItem(.separator())
    let st = engine.statusText(mode: mode)
    let status = NSMenuItem(title: st, action: nil, keyEquivalent: "")
    status.isEnabled = false
    menu.addItem(status)
    // "Plan: Free · Upgrade…" opens the upgrade sheet; on Cloud it just opens the Plan page.
    let planStatus = Entitlements.shared.planStatus
    let planItem = NSMenuItem(title: planStatus.menuLine, action: #selector(openPlan), keyEquivalent: "")
    planItem.target = self
    planItem.toolTip = planStatus.canUpgrade || planStatus.isExpired ? "See the plans" : "Open the Plan page"
    menu.addItem(planItem)
    let help = NSMenuItem(title: keySettings.hintText, action: nil, keyEquivalent: "")
    help.isEnabled = false
    menu.addItem(help)
    menu.addItem(.separator())

    let open = NSMenuItem(title: "Open JustSayIt…", action: #selector(openMainWindow), keyEquivalent: "")
    open.target = self
    menu.addItem(open)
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

    let vocabItem = NSMenuItem(title: "Edit Vocabulary…", action: #selector(editVocab), keyEquivalent: "")
    vocabItem.target = self
    menu.addItem(vocabItem)

    let cardItem = NSMenuItem(title: "Show result after pasting", action: #selector(toggleCard), keyEquivalent: "")
    cardItem.target = self
    cardItem.state = showResultCard ? .on : .off
    menu.addItem(cardItem)

    let recentItem = NSMenuItem(title: "Recent", action: nil, keyEquivalent: "")
    let rsub = NSMenu()
    let recentItems = history.latest(10)
    if recentItems.isEmpty {
      let none = NSMenuItem(title: "Nothing yet", action: nil, keyEquivalent: "")
      none.isEnabled = false
      rsub.addItem(none)
    }
    for item in recentItems {
      let one = item.text.split(whereSeparator: \.isNewline).joined(separator: " ")
      let title = flagEmoji(for: item.lang) + " " + (one.count > 50 ? String(one.prefix(50)) + "…" : one)
      let it = NSMenuItem(title: title, action: #selector(copyRecent(_:)), keyEquivalent: "")
      it.target = self
      it.representedObject = item.text
      rsub.addItem(it)
    }
    recentItem.submenu = rsub
    menu.addItem(recentItem)

    menu.addItem(.separator())
    let login = NSMenuItem(title: "Run in Background", action: #selector(toggleLogin), keyEquivalent: "")
    login.target = self
    login.state = BackgroundAgent.isOn ? .on : .off
    menu.addItem(login)
    menu.addItem(.separator())
    if AppUpdater.isConfigured {
      let updates = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
      updates.target = self
      menu.addItem(updates)
    }
    let report = NSMenuItem(title: "Report a Problem…", action: #selector(reportProblem), keyEquivalent: "")
    report.target = self
    menu.addItem(report)
    let about = NSMenuItem(title: "About JustSayIt \(Self.version)", action: #selector(showAbout), keyEquivalent: "")
    about.target = self
    menu.addItem(about)
    menu.addItem(NSMenuItem(title: "Quit JustSayIt…", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
  }

  @objc private func pickMode(_ sender: NSMenuItem) {
    guard let raw = sender.representedObject as? String, let m = Mode(rawValue: raw) else { return }
    modeModel.mode = m   // saves it and (onChange) reads this mode's cleanup prompts into the model now
  }

  @objc private func openMainWindow() { MainWindowController.shared.show() }

  @objc private func openPlan() {
    let status = Entitlements.shared.planStatus
    if status.canUpgrade || status.isExpired {
      MainWindowController.shared.present { $0.plan.showUpgrade() }
    } else {
      MainWindowController.shared.show(page: .models)
    }
  }

  @objc private func editVocab() { MainWindowController.shared.show() }   // the window's Dictionary page is one click away

  @objc private func toggleCard() {
    UserDefaults.standard.set(!showResultCard, forKey: Self.showCardKey)
    if !showResultCard { card.hide() }
  }

  @objc private func copyRecent(_ sender: NSMenuItem) {
    if let t = sender.representedObject as? String { Paster.copy(t) }
  }

  @objc private func checkForUpdates() { AppUpdater.shared.checkNow() }

  /// "Report a Problem…": the window comes up on Settings with the report sheet open.
  @objc private func reportProblem() {
    guard preview == nil, !AppUpdater.isUpdateTestCopy else { return }
    MainWindowController.shared.present { model in
      model.page = .settings
      model.diag.openReport()
    }
  }

  /// The diagnostic log and crash reports (DiagnosticsCenter.swift). Only a real launch starts them.
  private func startDiagnostics() {
    diagStarted = true
    let diag = DiagnosticsCenter.shared
    diag.busy.provider = { [weak self] in self?.machine.phase != .idle }   // the sender waits while a dictation is going on
    diag.start()
    let mic = AVCaptureDevice.authorizationStatus(for: .audio)
    DiagnosticsLog.shared.info(.permissions, "microphone \(mic == .authorized ? "allowed" : mic == .notDetermined ? "not asked yet" : "not allowed"), accessibility \(Paster.isTrusted(prompt: false) ? "allowed" : "not allowed"), input monitoring \(CGPreflightListenEventAccess() ? "allowed" : "not allowed")")
  }

  @objc private func showAbout() {
    NSApp.activate(ignoringOtherApps: true)
    let credits = NSAttributedString(
      string: "\(keySettings.hintText). The dictation key is Right Option by default. Everything runs on this Mac, offline once the models are downloaded.",
      attributes: [.font: NSFont.systemFont(ofSize: 11)])
    NSApp.orderFrontStandardAboutPanel(options: [
      .applicationName: "JustSayIt",
      .applicationVersion: Self.version,
      .version: "",
      .credits: credits,
    ])
  }

  @objc private func toggleLogin() {
    do { try BackgroundAgent.set(!BackgroundAgent.isOn) } catch {
      if BackgroundAgent.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
      DiagnosticsLog.shared.warn(.app, "run in background could not be changed", error: error)
    }
  }
}
