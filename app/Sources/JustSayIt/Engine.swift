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

  init() {
    do { modelManager = try ModelManager() } catch { manifestError = "Model list is unreadable" }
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

  /// 16 kHz mono samples in, text out.
  func transcribe(_ samples: [Float], mode: Mode) async throws -> TranscriptionResult {
    try await speech.transcribe(samples, mode: mode)
  }

  /// One short line without the home folder path.
  private static func short(_ text: String) -> String {
    let one = text.replacingOccurrences(of: NSHomeDirectory(), with: "~")
      .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return String(one.prefix(90))
  }
}
