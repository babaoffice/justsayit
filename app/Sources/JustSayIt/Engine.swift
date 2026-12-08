import Foundation

struct Health { var asr: Bool; var llm: Bool }

struct TranscribeResult: Decodable {
  var raw: String
  var text: String
  var asr_ms: Double?
  var llm_ms: Double?
  var cleaned: Bool?
}

/// Talks to the Python engine on 127.0.0.1:47821 and, if it isn't running, starts it as a child process.
final class EngineManager {
  // JUSTSAYIT_PORT is the same variable the engine reads; it lets a test copy run beside the real one.
  static let base = URL(string: "http://127.0.0.1:\(ProcessInfo.processInfo.environment["JUSTSAYIT_PORT"] ?? "47821")")!
  static let home = FileManager.default.homeDirectoryForCurrentUser
  static let logURL = home.appendingPathComponent("Library/Logs/JustSayIt/engine.log")
  static let engineDir = home.appendingPathComponent("projects/justsayit/engine")

  private(set) var process: Process?
  private var lastStart = Date.distantPast

  var isChildRunning: Bool { process?.isRunning ?? false }

  static func health() async -> Health? {
    var req = URLRequest(url: base.appendingPathComponent("health"))
    req.timeoutInterval = 1.5
    guard let (data, _) = try? await URLSession.shared.data(for: req),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    return Health(asr: obj["asr"] as? Bool ?? false, llm: obj["llm"] as? Bool ?? false)
  }

  /// Starts the engine child process (if we don't already have a running one and haven't just tried).
  func startIfNeeded() {
    if isChildRunning || Date().timeIntervalSince(lastStart) < 10 { return }
    lastStart = Date()
    let fm = FileManager.default
    try? fm.createDirectory(at: Self.logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    if !fm.fileExists(atPath: Self.logURL.path) { fm.createFile(atPath: Self.logURL.path, contents: nil) }
    let p = Process()
    p.executableURL = Self.home.appendingPathComponent(".local/bin/uv")
    p.arguments = ["run", "--project", Self.engineDir.path, "python", Self.engineDir.appendingPathComponent("server.py").path]
    p.currentDirectoryURL = Self.engineDir
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = "\(Self.home.path)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    env["PYTHONUNBUFFERED"] = "1"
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
      throw NSError(domain: "JustSayIt", code: http.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "Engine error \(http.statusCode)"])
    }
    return try JSONDecoder().decode(TranscribeResult.self, from: data)
  }
}
