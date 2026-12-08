import CryptoKit
import Foundation
import Security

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
///
/// The engine is a local web server, so it only answers a caller that knows a random token: the app makes a new one
/// each time it starts the engine, hands it over in an environment variable (not on the command line) and keeps a
/// copy in a file only this user can read. Before sending any audio the app also checks that whatever answers on the
/// port really knows that token (see `verifyEngine`), so another program squatting on the port gets nothing.
final class EngineManager {
  // JUSTSAYIT_PORT is the same variable the engine reads; it lets a test copy run beside the real one.
  static let port = ProcessInfo.processInfo.environment["JUSTSAYIT_PORT"] ?? "47821"
  static let base = URL(string: "http://127.0.0.1:\(port)")!
  static let home = FileManager.default.homeDirectoryForCurrentUser
  static let logURL = home.appendingPathComponent("Library/Logs/JustSayIt/engine.log")
  /// Development source folder, used only when the app has no bundled Python.
  static let engineDir = home.appendingPathComponent("projects/justsayit/engine")
  static let bundledPython = Bundle.main.resourceURL?.appendingPathComponent("python/bin/python3")
  static let bundledServer = Bundle.main.resourceURL?.appendingPathComponent("engine/server.py")
  static let workDir = home.appendingPathComponent("Library/Application Support/JustSayIt")
  /// Same name rule as the engine, so a test copy on another port never touches the real token.
  static let tokenURL: URL = {
    if let p = ProcessInfo.processInfo.environment["JUSTSAYIT_TOKEN_FILE"], !p.isEmpty { return URL(fileURLWithPath: p) }
    return workDir.appendingPathComponent(port == "47821" ? "engine.token" : "engine-\(port).token")
  }()
  static let tokenHeader = "X-JustSayIt-Token"

  /// Loopback only: no system proxy, no cache, no cookies, nothing written to disk.
  static let session: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.connectionProxyDictionary = [:]
    c.urlCache = nil
    c.httpCookieStorage = nil
    c.httpShouldSetCookies = false
    c.requestCachePolicy = .reloadIgnoringLocalCacheData
    c.waitsForConnectivity = false
    return URLSession(configuration: c)
  }()

  static var hasBundledEngine: Bool {
    guard let py = bundledPython, let sv = bundledServer else { return false }
    let fm = FileManager.default
    return fm.isExecutableFile(atPath: py.path) && fm.fileExists(atPath: sv.path)
  }

  /// Running the engine from the source folder (with uv) is for development only: `build-app.sh --no-engine` marks
  /// the app for it, and so does running the bare executable. A normal build never runs code from ~/projects.
  static var devEngineAllowed: Bool {
    Bundle.main.object(forInfoDictionaryKey: "JustSayItDevEngine") != nil || Bundle.main.bundleIdentifier == nil
  }

  private(set) var process: Process?
  private var stdinPipe: Pipe?   // the engine exits when this closes, i.e. when we are gone
  private var lastStart = Date.distantPast

  var isChildRunning: Bool { process?.isRunning ?? false }

  // MARK: private files

  /// Creates a folder only this user can open (and tightens one that already exists).
  static func makePrivateDir(_ url: URL) {
    let fm = FileManager.default
    try? fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
  }

  /// Writes a file that is never visible with looser permissions than 0600, and replaces the old one atomically.
  static func writePrivate(_ text: String, to url: URL) throws {
    makePrivateDir(url.deletingLastPathComponent())
    let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).\(getpid()).tmp")
    unlink(tmp.path)
    let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let bytes = Array(text.utf8)
    let ok = bytes.withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count) == $0.count }
    close(fd)
    guard ok, rename(tmp.path, url.path) == 0 else {
      unlink(tmp.path)
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  }

  static func randomHex(bytes n: Int) -> String {
    var b = [UInt8](repeating: 0, count: n)
    guard SecRandomCopyBytes(kSecRandomDefault, n, &b) == errSecSuccess else { fatalError("no secure random numbers") }
    return b.map { String(format: "%02x", $0) }.joined()
  }

  static func loadToken() -> String? {
    guard let s = try? String(contentsOf: tokenURL, encoding: .utf8) else { return nil }
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    return t.count >= 32 ? t : nil
  }

  /// The log folder and file are private. Old versions wrote every dictated sentence into the log, so the first
  /// time this version runs it starts a clean file. The log is also kept from growing without limit.
  static func prepareLog() {
    let fm = FileManager.default
    makePrivateDir(logURL.deletingLastPathComponent())
    let old = logURL.appendingPathExtension("1")
    let key = "engineLogCleared.v1"
    if !UserDefaults.standard.bool(forKey: key) {
      try? fm.removeItem(at: logURL)
      try? fm.removeItem(at: old)
      UserDefaults.standard.set(true, forKey: key)
    }
    if let size = (try? fm.attributesOfItem(atPath: logURL.path))?[.size] as? Int, size > 5_000_000 {
      try? fm.removeItem(at: old)
      try? fm.moveItem(at: logURL, to: old)
      try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: old.path)
    }
    if fm.fileExists(atPath: logURL.path) {
      try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: logURL.path)
    } else {
      fm.createFile(atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
    }
  }

  // MARK: talking to the engine

  static func health() async -> Health? {
    var req = URLRequest(url: base.appendingPathComponent("health"))
    req.timeoutInterval = 1.5
    guard let (data, _) = try? await session.data(for: req),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    var models: ModelsStatus?
    if let m = obj["models"] as? [String: Any], let st = (m["state"] as? String).flatMap(ModelsStatus.State.init(rawValue:)) {
      models = ModelsStatus(state: st, progress: (m["progress"] as? NSNumber)?.doubleValue ?? 0, detail: m["detail"] as? String ?? "")
    }
    return Health(asr: obj["asr"] as? Bool ?? false, llm: obj["llm"] as? Bool ?? false, models: models)
  }

  /// Makes sure whatever answers on the port knows our token, before the token or any audio is sent to it.
  /// The engine returns HMAC-SHA256(token, nonce) from /health?nonce=...; a program that merely grabbed the port can't.
  private static func verifyEngine(token: String) async throws {
    let nonce = randomHex(bytes: 16)
    var comps = URLComponents(url: base.appendingPathComponent("health"), resolvingAgainstBaseURL: false)!
    comps.queryItems = [URLQueryItem(name: "nonce", value: nonce)]
    var req = URLRequest(url: comps.url!)
    req.timeoutInterval = 5
    let wrong = EngineError(message: "Another program (or an old engine) is using port \(port). Quit it, then reopen JustSayIt.")
    guard let (data, _) = try? await session.data(for: req),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let proof = obj["proof"] as? String else { throw wrong }
    let mac = HMAC<SHA256>.authenticationCode(for: Data(nonce.utf8), using: SymmetricKey(data: Data(token.utf8)))
    let expected = mac.map { String(format: "%02x", $0) }.joined()
    guard proof == expected else { throw wrong }
  }

  /// Starts the engine child process (if we don't already have a running one and haven't just tried).
  func startIfNeeded() {
    if isChildRunning || Date().timeIntervalSince(lastStart) < 10 { return }
    lastStart = Date()
    Self.prepareLog()
    let inherited = ProcessInfo.processInfo.environment
    let token = Self.randomHex(bytes: 32)
    let p = Process()
    var env: [String: String]
    if Self.hasBundledEngine, let py = Self.bundledPython, let sv = Self.bundledServer {
      // Installed app: the Python and engine inside the bundle, nothing from the system or the source folder, and
      // only the few environment variables it needs (no PATH entries a user or installer can write to, no
      // DYLD_*, PYTHON*, or HF_ENDPOINT that could redirect where models come from).
      Self.makePrivateDir(Self.workDir)
      p.executableURL = py
      p.arguments = [sv.path]
      p.currentDirectoryURL = Self.workDir
      env = [:]
      let keep = ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "TZ", "HF_HOME", "HF_HUB_CACHE",
                  "XDG_CACHE_HOME", "http_proxy", "https_proxy", "all_proxy", "no_proxy", "HTTP_PROXY", "HTTPS_PROXY",
                  "ALL_PROXY", "NO_PROXY", "SSL_CERT_FILE", "SSL_CERT_DIR", "REQUESTS_CA_BUNDLE"]
      for k in keep { if let v = inherited[k] { env[k] = v } }
      for (k, v) in inherited where k.hasPrefix("JUSTSAYIT_") { env[k] = v }
      env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
      env["PYTHONNOUSERSITE"] = "1"
      env["PYTHONDONTWRITEBYTECODE"] = "1"
    } else if Self.devEngineAllowed {
      // Development fallback: run from the source folder with uv.
      p.executableURL = Self.home.appendingPathComponent(".local/bin/uv")
      p.arguments = ["run", "--project", Self.engineDir.path, "python", Self.engineDir.appendingPathComponent("server.py").path]
      p.currentDirectoryURL = Self.engineDir
      env = inherited.filter { !$0.key.hasPrefix("DYLD_") && !$0.key.hasPrefix("PYTHON") }
      env["PATH"] = "\(Self.home.path)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    } else {
      NSLog("JustSayIt: the bundled engine is missing; not starting anything else")
      return
    }
    env["PYTHONUNBUFFERED"] = "1"
    env["PYTHONUTF8"] = "1"
    env["JUSTSAYIT_TOKEN"] = token          // environment, not argv: the process list doesn't show it
    env["JUSTSAYIT_PARENT_WATCH"] = "1"     // engine quits when we do, even if we crash
    do { try Self.writePrivate(token + "\n", to: Self.tokenURL) } catch {
      NSLog("JustSayIt: could not write the engine token: \(error)")
      return
    }
    p.environment = env
    let pipe = Pipe()                       // we keep the write end; when we die the engine sees EOF and exits
    p.standardInput = pipe
    if let log = try? FileHandle(forWritingTo: Self.logURL) {
      log.seekToEndOfFile()
      p.standardError = log
      p.standardOutput = log
    }
    do { try p.run(); process = p; stdinPipe = pipe } catch {
      NSLog("JustSayIt: could not start engine: \(error)")
    }
  }

  func stop() {
    try? stdinPipe?.fileHandleForWriting.close()
    stdinPipe = nil
    guard let p = process, p.isRunning else { return }
    p.terminate()
    p.waitUntilExit()
  }

  enum Mode: String { case spoken, written, raw }

  static func transcribe(wav: Data, mode: Mode) async throws -> TranscribeResult {
    guard let token = loadToken() else {
      throw EngineError(message: "No engine token. Quit JustSayIt and open it again.")
    }
    try await verifyEngine(token: token)
    var comps = URLComponents(url: base.appendingPathComponent("transcribe"), resolvingAgainstBaseURL: false)!
    comps.queryItems = [URLQueryItem(name: "mode", value: mode.rawValue)]
    var req = URLRequest(url: comps.url!)
    req.httpMethod = "POST"
    req.httpBody = wav
    req.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
    req.setValue(token, forHTTPHeaderField: tokenHeader)
    req.timeoutInterval = 180
    let (data, resp) = try await session.data(for: req)
    if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
      let detail = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
      if http.statusCode == 503 {
        throw EngineError(message: detail ?? "Speech model not ready yet", notReady: true)
      }
      if http.statusCode == 401 || http.statusCode == 403 {
        throw EngineError(message: "The engine refused the request. Quit JustSayIt and open it again.")
      }
      throw EngineError(message: detail ?? "Engine error \(http.statusCode)")
    }
    return try JSONDecoder().decode(TranscribeResult.self, from: data)
  }
}
