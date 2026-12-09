import AVFoundation
import Combine
import JSICore
import SwiftUI
import UIKit

enum Phase: Equatable { case idle, recording, transcribing }
enum DictationSource: String { case app, keyboard }

/// Everything the screens show, and the dictation flow: record -> recognise -> tidy -> clipboard / history / keyboard.
///
/// Two ways to dictate:
///  - In the app: tap the mic, speak, tap again. The microphone is open only while recording.
///  - From the keyboard ("dictation session"): the keyboard's first mic tap opens this app by URL (`justsayit://dictate`).
///    The app opens the microphone and, thanks to the audio background mode, keeps it open while the user swipes back to
///    their app. From then on the keyboard's mic button starts and stops recording by Darwin notification, with no app
///    switch. The session closes by itself after `Settings.sessionMinutes` without a dictation.
@MainActor
final class AppModel: ObservableObject {
  static let shared = AppModel()

  let settings = Settings.shared

  // MARK: dictation
  @Published private(set) var phase: Phase = .idle
  @Published private(set) var levels: [Float] = []
  @Published private(set) var recordingSeconds: Double = 0
  @Published var result: DictationResult?
  @Published private(set) var history: [DictationResult] = []
  /// A short line under the mic: a problem, or a cloud fallback.
  @Published var notice: String?
  @Published var justCopied = false

  // MARK: keyboard session
  @Published private(set) var sessionActive = false
  @Published private(set) var sessionEnds: Date?
  /// True right after the keyboard opened the app: show "Session is on, swipe back".
  @Published var showSessionHandoff = false

  // MARK: licence (JustSayIt Cloud)
  /// The licence screen is open (from Settings, the Home banner, or a `justsayit://license?key=` link).
  @Published var showLicence = false
  /// What happened to a licence that arrived by link ("JustSayIt Cloud is on", or why it was refused).
  @Published var licenceMessage: String?

  // MARK: models
  @Published private(set) var downloadStatus: ModelManager.Status?
  @Published private(set) var speechInstalled = false
  @Published private(set) var modelBytesOnDisk: Int64 = 0

  let capture = AudioCapture()
  private(set) var files: ModelFiles
  private let pipeline: SpeechPipeline
  private var speechManager: ModelManager?
  private var downloadTask: Task<Void, Never>?
  private var bag = Set<AnyCancellable>()
  private var ticker: Timer?
  private var heartbeat: Timer?
  private var recordingSource: DictationSource = .app
  private var engineOwnedByDictation = false
  private var observers: [DarwinObserver] = []
  private var lastStateWrite = Date.distantPast

  init() {
    let f = (try? ModelFiles()) ?? { fatalError("models.json is missing from JSICore") }()
    files = f
    pipeline = SpeechPipeline(files: f)
    history = Self.loadHistory()
    result = SharedStore.latest().flatMap { l in history.first { $0.id == l.id } } ?? history.first
    refreshModelState()
    capture.onLimit = { [weak self] in DispatchQueue.main.async { self?.stopDictation() } }
    capture.onInterruption = { [weak self] in
      DispatchQueue.main.async {
        guard let self else { return }
        if self.phase == .recording { self.stopDictation() }
        else if self.sessionActive { self.endSession(reason: "The microphone was taken by another app.") }
      }
    }
    // Keyboard -> app commands (only act while a session is open).
    observers = [
      DarwinObserver(Darwin.startRequested) { [weak self] in
        guard let self, self.sessionActive else { return }
        self.startDictation(source: .keyboard)
      },
      DarwinObserver(Darwin.stopRequested) { [weak self] in
        guard let self, self.sessionActive, self.phase == .recording else { return }
        self.stopDictation()
      },
    ]
    SharedStore.saveState(DictationState())  // a crash must not leave an old "recording" for the keyboard
    // Clean the disk of a model left half-installed by an older run, and quietly get the tiny VAD file.
    Task { await self.prepareVAD() }
  }

  // MARK: - dictation flow

  var micAllowed: Bool { AudioCapture.permission == .granted }

  /// Tap on the in-app mic button.
  func toggle() {
    switch phase {
    case .idle: startDictation(source: .app)
    case .recording: stopDictation()
    case .transcribing: break
    }
  }

  func startDictation(source: DictationSource) {
    guard phase == .idle else { return }
    guard readyToDictate() else { return }
    Task {
      if AudioCapture.permission == .undetermined { _ = await AudioCapture.requestPermission() }
      guard AudioCapture.permission == .granted else {
        notice = "Microphone access is off. Turn it on in Settings > JustSayIt."
        return
      }
      guard phase == .idle else { return }
      do {
        engineOwnedByDictation = !capture.engineRunning
        if engineOwnedByDictation { try capture.startEngine() }
      } catch {
        engineOwnedByDictation = false
        notice = "Could not open the microphone: \(error.localizedDescription)"
        return
      }
      notice = nil
      justCopied = false
      recordingSource = source
      levels = []
      recordingSeconds = 0
      capture.beginCapture()
      phase = .recording
      startTicker()
      if sessionActive { extendSession() }
      publishState(force: true)
    }
  }

  func stopDictation() {
    guard phase == .recording else { return }
    ticker?.invalidate(); ticker = nil
    let samples = capture.endCapture()
    if engineOwnedByDictation { capture.stopEngine(); engineOwnedByDictation = false }
    phase = .transcribing
    publishState(force: true)
    let source = recordingSource
    let plan = settings.cloudPlan()
    let style = settings.tidyStyle
    let languages = LanguagePreference.stored()
    let fallback = settings.fallbackOnDevice && (settings.mode == .cloudAPI || settings.mode == .justsayitCloud)
    // Keep running if the user swipes away while the text is being made.
    var bg = UIBackgroundTaskIdentifier.invalid
    bg = UIApplication.shared.beginBackgroundTask(withName: "JustSayIt transcribe") { UIApplication.shared.endBackgroundTask(bg) }
    Task {
      defer { if bg != .invalid { UIApplication.shared.endBackgroundTask(bg) } }
      do {
        let t = try await pipeline.transcribe(samples, languages: languages, plan: plan, style: style, allowDeviceFallback: fallback)
        finish(t, source: source)
      } catch {
        let line = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        notice = "Could not transcribe: \(line)"
        phase = .idle
        publishState(force: true)
      }
    }
  }

  private func finish(_ t: Transcript, source: DictationSource) {
    phase = .idle
    notice = t.note.isEmpty ? nil : t.note
    if t.text.isEmpty {
      notice = t.note.isEmpty ? "Didn't catch anything. Try again a little closer." : t.note
      publishState(force: true)
      return
    }
    let r = DictationResult(text: t.text, lang: t.lang, via: t.via, source: source.rawValue)
    result = r
    history.insert(r, at: 0)
    if history.count > Self.historyLimit { history.removeLast(history.count - Self.historyLimit) }
    Self.saveHistory(history)
    SharedStore.saveLatest(r)
    // A keyboard dictation is inserted by the keyboard itself; do not overwrite what is on the clipboard.
    if settings.autoCopy && source == .app { copy(r.text, flash: true) }
    if sessionActive { extendSession() }
    publishState(force: true)
  }

  /// False (with a notice) when the chosen mode cannot run yet.
  private func readyToDictate() -> Bool {
    switch settings.mode {
    case .justsayitCloud:
      if !settings.hasCloud {
        notice = settings.licenceExpired ? "Your JustSayIt Cloud licence has expired (Settings > Licence)." : "JustSayIt Cloud needs a licence (Settings > Licence)."
        return false
      }
    case .cloudAPI:
      if !settings.cloudReady {
        notice = "Add your \(settings.speechProvider.label) API key first (Settings)."
        return false
      }
    case .onDevice:
      if !speechInstalled {
        notice = "The on-device model is not downloaded yet (Settings)."
        return false
      }
    }
    return true
  }

  func copy(_ text: String, flash: Bool = false) {
    UIPasteboard.general.string = text
    guard flash else { return }
    justCopied = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.justCopied = false }
  }

  func select(_ r: DictationResult) { result = r }

  func delete(_ r: DictationResult) {
    history.removeAll { $0.id == r.id }
    Self.saveHistory(history)
    if result?.id == r.id { result = history.first }
  }

  func clearHistory() {
    history = []; result = nil
    Self.saveHistory([])
  }

  private func startTicker() {
    ticker?.invalidate()
    ticker = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.phase == .recording else { return }
        let new = self.capture.drainLevels()
        if !new.isEmpty {
          self.levels.append(contentsOf: new)
          if self.levels.count > 120 { self.levels.removeFirst(self.levels.count - 120) }
        }
        self.recordingSeconds = self.capture.captureSeconds
        self.publishState(force: false)
      }
    }
  }

  // MARK: - keyboard session

  /// Opens the microphone and keeps it open until the idle timeout (or `endSession`).
  func startSession() async {
    if AudioCapture.permission == .undetermined { _ = await AudioCapture.requestPermission() }
    guard AudioCapture.permission == .granted else {
      notice = "Microphone access is off. Turn it on in Settings > JustSayIt."
      return
    }
    if !sessionActive {
      do { try capture.startEngine() } catch {
        notice = "Could not open the microphone: \(error.localizedDescription)"
        return
      }
      sessionActive = true
      heartbeat?.invalidate()
      heartbeat = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.beat() }
      }
    }
    extendSession()
    publishState(force: true)
  }

  func endSession(reason: String? = nil) {
    guard sessionActive else { return }
    if phase == .recording {
      _ = capture.endCapture(); ticker?.invalidate(); ticker = nil; phase = .idle
    }
    capture.stopEngine()
    heartbeat?.invalidate(); heartbeat = nil
    sessionActive = false
    sessionEnds = nil
    showSessionHandoff = false
    if let reason { notice = reason }
    publishState(force: true)
  }

  private func extendSession() {
    sessionEnds = Date().addingTimeInterval(Double(settings.sessionMinutes) * 60)
  }

  private func beat() {
    if phase == .idle, let end = sessionEnds, Date() >= end {
      endSession(reason: "Keyboard session ended after \(settings.sessionMinutes) minutes without dictation.")
      return
    }
    publishState(force: true)
  }

  /// Writes what the keyboard needs to know: at most 10 times a second while recording.
  private func publishState(force: Bool) {
    let now = Date()
    guard force || now.timeIntervalSince(lastStateWrite) > 0.1 else { return }
    lastStateWrite = now
    var s = DictationState()
    s.session = sessionActive
    s.phase = phase == .recording ? .recording : (phase == .transcribing ? .transcribing : .idle)
    s.level = phase == .recording ? (levels.last ?? 0) : 0
    s.sessionEnds = sessionEnds
    s.updated = now
    SharedStore.saveState(s)
  }

  /// `justsayit://dictate` (from the keyboard) and friends.
  func handle(url: URL) {
    guard url.scheme == "justsayit" else { return }
    if url.host == "license", let key = License.key(fromURL: url) {
      applyLicence(key)
      return
    }
    if url.host == "dictate" {
      guard settings.onboarded else { return }
      showSessionHandoff = true
      Task { await startSession() }
    }
  }

  /// A pasted licence or a `justsayit://license?key=` link: saves it and shows the result on the licence screen.
  @discardableResult
  func applyLicence(_ text: String) -> Bool {
    switch settings.setLicence(text) {
    case .success(let p):
      licenceMessage = p.has("cloud") ? "JustSayIt Cloud is on" + (p.paidUntil.map { ", paid until \($0.formatted(date: .abbreviated, time: .omitted))." } ?? ".")
                                       : "Licence saved. It does not include JustSayIt Cloud."
      showLicence = true
      return true
    case .failure(let e):
      licenceMessage = e.message
      showLicence = true
      return false
    }
  }

  // MARK: - models (optional)

  func refreshModelState() {
    speechInstalled = files.speechInstalled
    modelBytesOnDisk = files.speechBytes
  }

  /// The tiny VAD file (2 MB) is fetched quietly: with it, silence is cut before a cloud upload.
  private func prepareVAD() async {
    if !files.vadInstalled, let m = try? ModelManifest(entries: ModelFiles.vadManifest().entries) {
      markModelsDirectoryPrivate()
      let mgr = ModelManager(manifest: m)
      _ = await mgr.ensureAll()
    }
    await pipeline.loadVAD()
    if speechInstalled, settings.mode == .onDevice { try? await pipeline.loadSenseVoice() }
  }

  func downloadSpeechModel() {
    guard downloadTask == nil else { return }
    markModelsDirectoryPrivate()
    let mgr = ModelManager(manifest: files.manifest)
    speechManager = mgr
    downloadStatus = .loading
    mgr.$status.sink { [weak self] s in self?.downloadStatus = s }.store(in: &bag)
    downloadTask = Task {
      let ok = await mgr.ensureAll()
      refreshModelState()
      if ok {
        do { try await pipeline.loadSenseVoice() } catch { notice = "Model downloaded but did not load: \(error.localizedDescription)" }
      }
      downloadTask = nil
    }
  }

  func cancelDownload() {
    downloadTask?.cancel()
  }

  func deleteSpeechModel() {
    Task {
      await pipeline.unloadSenseVoice()
      for id in ["sensevoice", "sensevoice-tokens"] { try? FileManager.default.removeItem(at: files.url(id)) }
      try? FileManager.default.removeItem(at: files.directory.appendingPathComponent(".verified.json"))
      downloadStatus = nil
      refreshModelState()
      if settings.mode == .onDevice { settings.mode = .cloudAPI }
    }
  }

  /// The model folder is not part of an iCloud / iTunes backup (it can be downloaded again).
  private func markModelsDirectoryPrivate() {
    var dir = JSIPaths.supportDirectory
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    var v = URLResourceValues(); v.isExcludedFromBackup = true
    try? dir.setResourceValues(v)
  }

  /// Debug builds: loads a WAV file and runs it through the on-device path. Used by the proof run.
  func debugTranscribe(wav url: URL, languages: [String]) async -> String {
    guard let samples = Self.readWav(url) else { return "ERROR: cannot read wav" }
    do {
      try await pipeline.loadSenseVoice()
      let t = try await pipeline.transcribe(samples, languages: languages, plan: nil, style: .off, allowDeviceFallback: false)
      finish(t, source: .app)
      return "lang=\(t.lang) asr=\(t.asrMs)ms speech=\(String(format: "%.1f", t.speechSeconds))s text=\(t.text)"
    } catch { return "ERROR: \(error.localizedDescription)" }
  }

  /// A 16-bit PCM WAV at any rate, as 16 kHz mono floats.
  nonisolated static func readWav(_ url: URL) -> [Float]? {
    guard let file = try? AVAudioFile(forReading: url) else { return nil }
    let inFmt = file.processingFormat
    let out = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    guard let inBuf = AVAudioPCMBuffer(pcmFormat: inFmt, frameCapacity: AVAudioFrameCount(file.length)),
          (try? file.read(into: inBuf)) != nil, let conv = AVAudioConverter(from: inFmt, to: out) else { return nil }
    let cap = AVAudioFrameCount(Double(inBuf.frameLength) * 16000 / inFmt.sampleRate) + 1024
    guard let outBuf = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: cap) else { return nil }
    var given = false
    var err: NSError?
    conv.convert(to: outBuf, error: &err) { _, status in
      if given { status.pointee = .endOfStream; return nil }
      given = true; status.pointee = .haveData; return inBuf
    }
    guard err == nil, let ch = outBuf.floatChannelData?[0] else { return nil }
    return Array(UnsafeBufferPointer(start: ch, count: Int(outBuf.frameLength)))
  }

  // MARK: - history on disk (this app only; the keyboard sees just the latest result)

  static let historyLimit = 50
  private static var historyURL: URL {
    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("history.json")
  }
  private static func loadHistory() -> [DictationResult] {
    guard let data = try? Data(contentsOf: historyURL) else { return [] }
    let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
    return (try? d.decode([DictationResult].self, from: data)) ?? []
  }
  private static func saveHistory(_ h: [DictationResult]) {
    let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
    guard let data = try? e.encode(h) else { return }
    try? data.write(to: historyURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }
}
