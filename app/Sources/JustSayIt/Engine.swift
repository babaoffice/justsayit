import Foundation

/// State of the model download the engine does for itself on first run. Absent in older engines.
struct ModelsStatus {
  enum State: String { case ready, loading, downloading, missing, error }
  var state: State
  var progress: Double
  var detail: String
}

struct Health {
  var asr: Bool
  var llm: Bool
  var models: ModelsStatus?   // nil = engine too old to report it

  /// Why speech can't be used yet, as a short line for the menu and the overlay (nil = ready or unknown).
  var notReadyMessage: String? {
    if let m = models {
      switch m.state {
      case .ready: break
      case .loading: return "Loading models…"
      case .downloading: return "Downloading models… \(Int((min(max(m.progress, 0), 1) * 100).rounded()))%"
      case .missing: return m.detail.isEmpty ? "Models missing" : "Models missing: \(m.detail)"
      case .error: return m.detail.isEmpty ? "Model download failed" : "Model error: \(m.detail)"
      }
    }
    return asr ? nil : "Starting…"
  }
}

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

struct EngineError: LocalizedError {
  var message: String
  var notReady = false   // HTTP 503: speech not ready yet
  var errorDescription: String? { message }
}

struct TranscribeResult: Decodable {
  var raw: String
  var text: String
  var asr_ms: Double?
  var llm_ms: Double?
  var cleaned: Bool?
  var lang: String?
}

/// Talks to the Python engine on 127.0.0.1:47821 and, if it isn't running, starts it as a child process.
final class EngineManager {
  // JUSTSAYIT_PORT is the same variable the engine reads; it lets a test copy run beside the real one.
  static let base = URL(string: "http://127.0.0.1:\(ProcessInfo.processInfo.environment["JUSTSAYIT_PORT"] ?? "47821")")!
  static let home = FileManager.default.homeDirectoryForCurrentUser
  static let logURL = home.appendingPathComponent("Library/Logs/JustSayIt/engine.log")
  /// Development source folder, used only when the app has no bundled Python.
  static let engineDir = home.appendingPathComponent("projects/justsayit/engine")
  static let bundledPython = Bundle.main.resourceURL?.appendingPathComponent("python/bin/python3")
  static let bundledServer = Bundle.main.resourceURL?.appendingPathComponent("engine/server.py")
  static let workDir = home.appendingPathComponent("Library/Application Support/JustSayIt")

  static var hasBundledEngine: Bool {
    guard let py = bundledPython, let sv = bundledServer else { return false }
    let fm = FileManager.default
    return fm.isExecutableFile(atPath: py.path) && fm.fileExists(atPath: sv.path)
  }

  private(set) var process: Process?
  private var lastStart = Date.distantPast

  var isChildRunning: Bool { process?.isRunning ?? false }

  static func health() async -> Health? {
    var req = URLRequest(url: base.appendingPathComponent("health"))
    req.timeoutInterval = 1.5
    guard let (data, _) = try? await URLSession.shared.data(for: req),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    var models: ModelsStatus?
    if let m = obj["models"] as? [String: Any], let st = (m["state"] as? String).flatMap(ModelsStatus.State.init(rawValue:)) {
      models = ModelsStatus(state: st, progress: (m["progress"] as? NSNumber)?.doubleValue ?? 0, detail: m["detail"] as? String ?? "")
    }
    return Health(asr: obj["asr"] as? Bool ?? false, llm: obj["llm"] as? Bool ?? false, models: models)
  }

  /// Starts the engine child process (if we don't already have a running one and haven't just tried).
  func startIfNeeded() {
    if isChildRunning || Date().timeIntervalSince(lastStart) < 10 { return }
    lastStart = Date()
    let fm = FileManager.default
    try? fm.createDirectory(at: Self.logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    if !fm.fileExists(atPath: Self.logURL.path) { fm.createFile(atPath: Self.logURL.path, contents: nil) }
    let p = Process()
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = "\(Self.home.path)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    env["PYTHONUNBUFFERED"] = "1"
    if Self.hasBundledEngine, let py = Self.bundledPython, let sv = Self.bundledServer {
      // Installed app: the Python and engine inside the bundle, nothing from the system or the source folder.
      try? fm.createDirectory(at: Self.workDir, withIntermediateDirectories: true)
      p.executableURL = py
      p.arguments = [sv.path]
      p.currentDirectoryURL = Self.workDir
      env["PYTHONNOUSERSITE"] = "1"
      env["PYTHONDONTWRITEBYTECODE"] = "1"
      env["PYTHONHOME"] = nil
      env["PYTHONPATH"] = nil
    } else {
      // Development fallback: run from the source folder with uv.
      p.executableURL = Self.home.appendingPathComponent(".local/bin/uv")
      p.arguments = ["run", "--project", Self.engineDir.path, "python", Self.engineDir.appendingPathComponent("server.py").path]
      p.currentDirectoryURL = Self.engineDir
    }
    p.environment = env
    p.standardInput = FileHandle.nullDevice
    if let log = try? FileHandle(forWritingTo: Self.logURL) {
      log.seekToEndOfFile()
      p.standardError = log
      p.standardOutput = log
    }
    do { try p.run(); process = p } catch {
      NSLog("JustSayIt: could not start engine: \(error)")
    }
  }

  func stop() {
    guard let p = process, p.isRunning else { return }
    p.terminate()
    p.waitUntilExit()
  }

  enum Mode: String { case spoken, written, raw }

  static func transcribe(wav: Data, mode: Mode) async throws -> TranscribeResult {
    var comps = URLComponents(url: base.appendingPathComponent("transcribe"), resolvingAgainstBaseURL: false)!
    comps.queryItems = [URLQueryItem(name: "mode", value: mode.rawValue)]
    var req = URLRequest(url: comps.url!)
    req.httpMethod = "POST"
    req.httpBody = wav
    req.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
    req.timeoutInterval = 180
    let (data, resp) = try await URLSession.shared.data(for: req)
    if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
      let detail = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
      if http.statusCode == 503 {
        throw EngineError(message: detail ?? "Speech model not ready yet", notReady: true)
      }
      throw EngineError(message: detail ?? "Engine error \(http.statusCode)")
    }
    return try JSONDecoder().decode(TranscribeResult.self, from: data)
  }
}
