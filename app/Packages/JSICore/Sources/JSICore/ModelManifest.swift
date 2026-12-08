import Foundation

/// One downloadable model file.
public struct ModelEntry: Codable, Sendable, Equatable, Identifiable {
  /// Stable name: `vad`, `sensevoice`, `sensevoice-tokens`, `whisper`, `llm`.
  public var id: String
  /// HTTPS address, pinned to a commit or release.
  public var url: String
  /// Lowercase hex SHA-256 of the file, or "TODO" until it is filled in.
  public var sha256: String
  /// Exact size in bytes, or nil while the manifest says "TODO".
  public var bytes: Int64?
  /// Where the file goes, relative to the models folder.
  public var relativePath: String

  public init(id: String, url: String, sha256: String, bytes: Int64?, relativePath: String) {
    self.id = id
    self.url = url
    self.sha256 = sha256
    self.bytes = bytes
    self.relativePath = relativePath
  }

  /// True when both the hash and the size are real values, so the file can be verified.
  public var isPinned: Bool {
    bytes != nil && Self.isSHA256(sha256)
  }

  static func isSHA256(_ s: String) -> Bool {
    s.count == 64 && s.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }
  }

  enum CodingKeys: String, CodingKey { case id, url, sha256, bytes, relativePath }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    url = try c.decode(String.self, forKey: .url)
    let hash = try c.decode(String.self, forKey: .sha256).trimmingCharacters(in: .whitespaces).lowercased()
    sha256 = hash == "todo" ? "TODO" : hash
    relativePath = try c.decode(String.self, forKey: .relativePath)
    if let n = try? c.decode(Int64.self, forKey: .bytes) {
      bytes = n
    } else {
      bytes = nil  // "TODO"
    }
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(id, forKey: .id)
    try c.encode(url, forKey: .url)
    try c.encode(sha256, forKey: .sha256)
    if let bytes { try c.encode(bytes, forKey: .bytes) } else { try c.encode("TODO", forKey: .bytes) }
    try c.encode(relativePath, forKey: .relativePath)
  }
}

/// The list of model files the app needs.
public struct ModelManifest: Sendable, Equatable {
  public var entries: [ModelEntry]

  public init(entries: [ModelEntry]) { self.entries = entries }

  /// The manifest shipped in the package (`models.json`).
  public static func bundled() throws -> ModelManifest {
    guard let url = JSIResources.bundle?.url(forResource: "models", withExtension: "json") else {
      throw ModelError.manifestMissing
    }
    return try ModelManifest(json: Data(contentsOf: url))
  }

  /// Parses a manifest (a JSON array of entries). Rejects duplicate ids and unsafe relative paths.
  public init(json: Data) throws {
    let entries = try JSONDecoder().decode([ModelEntry].self, from: json)
    var seen = Set<String>()
    for e in entries {
      guard seen.insert(e.id).inserted else { throw ModelError.invalidManifest("duplicate id \(e.id)") }
      let comps = e.relativePath.split(separator: "/", omittingEmptySubsequences: false)
      if e.relativePath.isEmpty || e.relativePath.hasPrefix("/") || comps.contains("..") || comps.contains("") {
        throw ModelError.invalidManifest("unsafe path for \(e.id)")
      }
    }
    self.entries = entries
  }

  /// The entry with this id.
  public func entry(_ id: String) -> ModelEntry? { entries.first { $0.id == id } }
}

/// Errors from the model manifest and downloader. `description` is short and has no file paths, fit for the menu.
public enum ModelError: Error, Equatable, CustomStringConvertible {
  case manifestMissing
  case invalidManifest(String)
  case notPinned(String)
  case insecureURL(String)
  case insecureRedirect
  case httpStatus(Int)
  case sizeMismatch(id: String)
  case hashMismatch(id: String)
  case tooLarge(id: String)

  public var description: String {
    switch self {
    case .manifestMissing: return "model list is missing"
    case .invalidManifest(let why): return "invalid model list (\(why))"
    case .notPinned(let id): return "\(id) has no pinned hash, refusing to install it"
    case .insecureURL(let id): return "\(id) is not an HTTPS address"
    case .insecureRedirect: return "refused a redirect to a non-HTTPS address"
    case .httpStatus(let code): return "server answered HTTP \(code)"
    case .sizeMismatch(let id): return "\(id) has the wrong size"
    case .hashMismatch(let id): return "\(id) failed its integrity check"
    case .tooLarge(let id): return "\(id) is larger than expected"
    }
  }
}
