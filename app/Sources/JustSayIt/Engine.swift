import Combine
import Foundation
import JSICore
import JSIEngine

/// Flag emoji for the language code the engine reports (🌐 when unknown).
func flagEmoji(for lang: String?) -> String {
  let flags: [String: String] = [
    "yue": "🇭🇰", "zh": "🇨🇳", "en": "🇬🇧", "ja": "🇯🇵", "ko": "🇰🇷", "fr": "🇫🇷", "de": "🇩🇪", "es": "🇪🇸",
    "it": "🇮🇹", "pt": "🇵🇹", "ru": "🇷🇺", "ar": "🇸🇦", "hi": "🇮🇳", "th": "🇹🇭", "vi": "🇻🇳", "id": "🇮🇩",
    "ms": "🇲🇾", "tl": "🇵🇭", "tr": "🇹🇷", "nl": "🇳🇱", "pl": "🇵🇱", "uk": "🇺🇦", "sv": "🇸🇪", "he": "🇮🇱",
    "el": "🇬🇷", "cs": "🇨🇿",
  ]
  guard let l = lang?.lowercased(), !l.isEmpty else { return "🌐" }
  let base = String(l.split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? "")
  return flags[l] ?? flags[base] ?? "🌐"
}

/// Everything the app needs from the speech engine, in one place: first the model files (`ModelManager`: check,
/// download, verify), then the in-process `SpeechEngine` (VAD, SenseVoice, Whisper, cleanup model). No second
/// process, no local server, no token: the audio never leaves this process.
@MainActor
final class EngineController {
  private(set) var modelManager: ModelManager?
  private var manifestError: String?
  private let speech = SpeechEngine()
  /// Latest readiness, copied from the engine actor every half second while it loads.
  private(set) var readiness: EngineReadiness?   // nil until the engine has started
  private var engineStarted = false
  private var modelsReady = false
  private var watcher: Task<Void, Never>?
  /// The mode the app is in now; the cleanup prompts of this mode are read into the model once loading is over.
  var currentMode: Mode = .spoken

  init() {
    do { modelManager = try ModelManager() } catch {
      manifestError = "Model list is unreadable"
      DiagnosticsLog.shared.error(.modelDownload, "the bundled model list could not be read", error: error)
    }
  }

  /// Checks (and if needed downloads) the models, then starts loading them. Safe to call once at launch.
  func start() {
    guard watcher == nil else { return }
    watcher = Task { [weak self] in
      guard let self else { return }
      guard let mm = self.modelManager else { return }
      let ok = await mm.ensureAll()
      PrivateFiles.tighten()   // ensureAll rewrites .verified.json (new file, default mode): back to 0600
      guard ok else { return }
      self.modelsReady = true
      await self.speech.start()
      self.engineStarted = true
      // Copy the readiness while the background loader works (speech first, then Whisper, then cleanup).
      while !Task.isCancelled {
        let r = await self.speech.readiness
        self.readiness = r
        if r.finished { break }
        try? await Task.sleep(nanoseconds: 500_000_000)
      }
      if !Task.isCancelled { await self.speech.prewarm(mode: self.currentMode) }   // first dictation skips the prompt prefill
    }
  }

  /// Dictation can start once VAD + SenseVoice are loaded; Whisper and the cleanup model follow in the background.
  var isReady: Bool { engineStarted && readiness?.speech == true }

  /// Why speech can't be used yet, as a short line for the menu and the overlay (nil = ready).
  var notReadyMessage: String? {
    if let m = manifestError { return m }
    if let status = modelManager?.status, !modelsReady {
      switch status {
      case .ready: break
      case .loading: return "Checking models…"
      case .downloading(let p, _): return "Downloading models… \(Int((min(max(p, 0), 1) * 100).rounded()))%"
      case .error(let text): return text
      }
    }
    if readiness?.speech == true { return nil }
    if let r = readiness, r.finished, let why = r.errors.last { return "Speech model error: \(Self.short(why))" }
    return "Loading models…"
  }

  /// The menu's first line.
  func statusText(mode: Mode) -> String {
    if let why = notReadyMessage { return why }
    if mode != .raw && readiness?.llm != true {
      if let r = readiness, r.finished, let why = r.errors.last { return "Ready – cleanup off: \(Self.short(why))" }
      return "Ready – cleanup loading"
    }
    return "Ready"
  }

  /// Reads the cleanup prompts of `mode` into the model ahead of the first dictation (the user just switched mode).
  func prewarm(mode: Mode) {
    currentMode = mode
    guard readiness?.llm == true else { return }   // not loaded yet: the start-up prewarm will use `currentMode`
    Task { await speech.prewarm(mode: mode) }
  }

  /// Releases the models so that `exit()` is clean (llama.cpp / whisper.cpp assert in their static destructors
  /// otherwise). Waits for a model that is still loading. The engine is unusable afterwards.
  func shutdown() async {
    watcher?.cancel()
    await speech.shutdown()
  }

  /// 16 kHz mono samples in, text out.
  /// With the Models page set to a cloud mode, speech and/or cleanup go to the chosen provider or server (see
  /// `CloudModels.swift`); a failed cloud call runs on this Mac instead and `cloudNote` of the result says so.
  func transcribe(_ samples: [Float], mode: Mode, languages: [String]? = nil) async throws -> TranscriptionResult {
    // The Keychain read for the cloud key happens off the main thread; a key it cannot read without a dialog counts as
    // "no key", so that dictation falls back to this Mac.
    let plan = await ModelConfig.shared.cloudPlanInBackground(for: mode)
    try Task.checkCancellation()
    return try await speech.transcribe(samples, mode: mode, languages: languages, cloud: plan)
  }

  /// One short line without the home folder path.
  private static func short(_ text: String) -> String {
    let one = text.replacingOccurrences(of: NSHomeDirectory(), with: "~")
      .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return String(one.prefix(90))
  }
}
