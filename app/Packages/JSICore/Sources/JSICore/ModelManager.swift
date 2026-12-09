import Foundation

/// Makes sure every model file in the manifest is on disk, downloading and verifying what is missing.
///
/// - A file is "present" when its size and SHA-256 match the manifest. The check runs once; the result is
///   cached in a stamp file keyed by size and modification time.
/// - Missing files download over HTTPS (redirects too) to a `.part` file, resume if a `.part` is left over,
///   are checked for size and SHA-256, and only then moved into place atomically.
/// - Entries whose hash is still "TODO" are refused unless `allowUnpinned` is set (development only).
@MainActor
public final class ModelManager: ObservableObject {
  /// What the menu shows.
  public enum Status: Equatable, Sendable {
    /// Every model file is verified and in place.
    case ready
    /// Checking files.
    case loading
    /// Downloading. `progress` is 0...1 over the bytes of all files being downloaded.
    case downloading(progress: Double, detail: String)
    /// Something failed; the text is short and has no file paths.
    case error(String)
  }

  /// Current state, for SwiftUI.
  @Published public private(set) var status: Status = .loading

  /// The model list this manager installs.
  public let manifest: ModelManifest
  /// Where the files go (`~/Library/Application Support/JustSayIt/models` by default).
  public let modelsDirectory: URL
  /// Development only: install entries even though their hash is still "TODO" (they are then not verified).
  /// Internal on purpose: a release build cannot turn pinning off.
  let allowUnpinned: Bool
  /// How many files this manager has hashed so far (the stamp cache keeps this at 0 on a normal launch).
  public private(set) var hashCount = 0

  private let allowInsecureLoopback: Bool
  private var running: Task<Bool, Never>?

  /// The designated initialiser. Internal, so only this module and `@testable` tests can change the two switches.
  /// - Parameters:
  ///   - manifest: the files to install.
  ///   - modelsDirectory: target folder.
  ///   - allowUnpinned: accept "TODO" hashes (dev only).
  ///   - allowInsecureLoopbackForTesting: also allow plain `http://127.0.0.1` URLs, so tests can use a local server.
  ///     Redirects to any other http address are still refused.
  init(manifest: ModelManifest, modelsDirectory: URL, allowUnpinned: Bool, allowInsecureLoopbackForTesting: Bool) {
    self.manifest = manifest
    self.modelsDirectory = modelsDirectory
    self.allowUnpinned = allowUnpinned
    self.allowInsecureLoopback = allowInsecureLoopbackForTesting
  }

  /// A manager that always requires pinned hashes and HTTPS.
  public convenience init(manifest: ModelManifest, modelsDirectory: URL = JSIPaths.modelsDirectory) {
    self.init(manifest: manifest, modelsDirectory: modelsDirectory,
              allowUnpinned: false, allowInsecureLoopbackForTesting: false)
  }

  /// A manager for the bundled manifest and the default folder.
  public convenience init() throws {
    self.init(manifest: try ModelManifest.bundled())
  }

  /// Where a model file will be (or is). Nil for an unknown id. Use `ensureAll()` first.
  public func fileURL(for id: String) -> URL? {
    manifest.entry(id).map { modelsDirectory.appendingPathComponent($0.relativePath) }
  }

  /// Checks every file and downloads what is missing. Updates `status`. Returns true when all files are ready.
  /// Calling it again while it runs waits for the running one.
  @discardableResult
  public func ensureAll() async -> Bool {
    if let running { return await running.value }
    let task = Task { await self.runEnsureAll() }
    running = task
    let ok = await task.value
    running = nil
    return ok
  }

  // MARK: run

  private func runEnsureAll() async -> Bool {
    status = .loading
    do {
      try JSIPaths.ensurePrivateDirectory(modelsDirectory)
      var stamps = ModelFiles.StampFile(directory: modelsDirectory)
      var missing: [ModelEntry] = []
      for e in manifest.entries {
        if try await isPresent(e, stamps: &stamps) { continue }
        missing.append(e)
      }
      stamps.save()
      if missing.isEmpty {
        status = .ready
        DiagnosticsLog.shared.info(.modelDownload, "models checked, all present")
        return true
      }
      for e in missing where !e.isPinned && !allowUnpinned { throw ModelError.notPinned(e.id) }

      // Weighted by bytes. Unknown sizes (unpinned dev entries) count as 1 until the server tells us.
      var totals: [String: Int64] = [:]
      var done: [String: Int64] = [:]
      for e in missing { totals[e.id] = e.bytes ?? 1; done[e.id] = 0 }
      let report: (String, String) -> Void = { [weak self] id, detail in
        guard let self else { return }
        let sum = totals.values.reduce(0, +)
        let got = done.values.reduce(0, +)
        self.status = .downloading(progress: sum > 0 ? min(1, Double(got) / Double(sum)) : 0, detail: detail)
      }
      for e in missing {
        let detail = Self.label(for: e.id)
        status = .downloading(progress: Double(done.values.reduce(0, +)) / Double(max(1, totals.values.reduce(0, +))),
                              detail: detail)
        try await install(e) { received, total in
          if let total, total > 0 { totals[e.id] = total }
          done[e.id] = received
          report(e.id, detail)
        }
        done[e.id] = totals[e.id]
        report(e.id, detail)
        if e.isPinned, let id = ModelFiles.identity(of: modelsDirectory.appendingPathComponent(e.relativePath)) {
          stamps.stamps[e.relativePath] = .init(id, sha256: e.sha256)
          stamps.save()
        }
      }
      status = .ready
      DiagnosticsLog.shared.info(.modelDownload, "models downloaded (\(missing.count) files)")
      return true
    } catch is CancellationError {
      status = .error("Model download was cancelled.")
      DiagnosticsLog.shared.info(.modelDownload, "model download cancelled")
      return false
    } catch {
      status = .error("Model download failed: \(Self.shortError(error)). Check the internet connection and reopen JustSayIt.")
      DiagnosticsLog.shared.error(.modelDownload, "model check or download failed", error: error)
      return false
    }
  }

  /// True when the file is there and matches the manifest (using the stamp cache when it can).
  private func isPresent(_ e: ModelEntry, stamps: inout ModelFiles.StampFile) async throws -> Bool {
    let url = modelsDirectory.appendingPathComponent(e.relativePath)
    guard let id = ModelFiles.identity(of: url) else { return false }
    guard e.isPinned, let bytes = e.bytes else { return false }  // an unverifiable file is never "present"
    guard id.size == bytes else { return false }
    if let s = stamps.stamps[e.relativePath], s.sha256 == e.sha256, s.matches(id) {
      return true
    }
    hashCount += 1
    let digest = try await Self.hash(url)
    guard digest == e.sha256, ModelFiles.identity(of: url) == id else { return false }  // unchanged while hashing
    stamps.stamps[e.relativePath] = .init(id, sha256: e.sha256)
    return true
  }

  /// Downloads one entry to `<path>.part`, verifies it and moves it into place.
  private func install(_ e: ModelEntry, progress: @escaping @MainActor (Int64, Int64?) -> Void) async throws {
    guard let url = URL(string: e.url) else { throw ModelError.insecureURL(e.id) }
    let dest = modelsDirectory.appendingPathComponent(e.relativePath)
    let part = dest.appendingPathExtension("part")
    try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    var attempt = 0
    while true {
      attempt += 1
      let hop = ProgressHop(progress)
      let downloader = FileDownloader(part: part, expectedBytes: e.bytes,
                                      allowInsecureLoopback: allowInsecureLoopback) { got, total in hop.send(got, total) }
      var resumed = false
      do {
        try await downloader.download(from: url)
        resumed = downloader.resumed
        try await verify(e, part: part)
        try ModelFiles.atomicMove(part, to: dest)
        return
      } catch let error as ModelError {
        switch error {
        case .hashMismatch, .sizeMismatch, .tooLarge:
          try? FileManager.default.removeItem(at: part)  // never keep a bad file
          // A resumed file may have been glued to a changed upstream: try once from scratch.
          if attempt == 1 && (resumed || downloader.resumed) { continue }
        case .httpStatus(416):
          try? FileManager.default.removeItem(at: part)  // our partial file does not fit: start over once
          if attempt == 1 { continue }
        default:
          break
        }
        throw error
      }
    }
  }

  /// Size and SHA-256 of the finished `.part` file against the manifest. Unpinned entries (dev) only need to be non-empty.
  private func verify(_ e: ModelEntry, part: URL) async throws {
    guard let id = ModelFiles.identity(of: part), id.size > 0 else { throw ModelError.sizeMismatch(id: e.id) }
    guard e.isPinned, let bytes = e.bytes else {
      if allowUnpinned { return }
      throw ModelError.notPinned(e.id)
    }
    guard id.size == bytes else { throw ModelError.sizeMismatch(id: e.id) }
    hashCount += 1
    guard try await Self.hash(part) == e.sha256 else { throw ModelError.hashMismatch(id: e.id) }
  }

  // MARK: helpers

  /// Hashes off the main actor.
  private nonisolated static func hash(_ url: URL) async throws -> String {
    try ModelFiles.sha256(ofFileAt: url)
  }

  static func label(for id: String) -> String {
    switch id {
    case "vad": return "Voice detection model"
    case "sensevoice", "sensevoice-tokens": return "Speech model (Chinese, Cantonese, Japanese, Korean)"
    case "whisper": return "Speech model (all other languages)"
    case "llm": return "Cleanup model"
    default: return "Model \(id)"
    }
  }

  /// One line for the menu: no home-folder path, not endless.
  static func shortError(_ error: Error) -> String {
    let text = (error as? ModelError)?.description ?? error.localizedDescription
    let oneLine = text.replacingOccurrences(of: NSHomeDirectory(), with: "~")
      .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    var short = String(oneLine.prefix(200))
    while short.hasSuffix(".") { short.removeLast() }
    return short
  }
}

/// Carries progress from the download delegate's queue to the main actor, keeping the order.
private final class ProgressHop: @unchecked Sendable {
  private let handler: @MainActor (Int64, Int64?) -> Void
  init(_ handler: @escaping @MainActor (Int64, Int64?) -> Void) { self.handler = handler }
  func send(_ got: Int64, _ total: Int64?) {
    let h = handler
    Task { @MainActor in h(got, total) }
  }
}
