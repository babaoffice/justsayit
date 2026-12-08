import Foundation

/// Why a model file was refused right before loading. `description` is short and has no file paths.
public enum ModelIntegrityError: Error, Equatable, CustomStringConvertible {
  case missing(String)
  case notInManifest(String)
  case notPinned(String)
  case changed(String)

  public var description: String {
    switch self {
    case .missing(let n): return "\(n) model file is missing or is not a regular file"
    case .notInManifest(let n): return "\(n) model file is not in the model list"
    case .notPinned(let n): return "\(n) model has no pinned hash"
    case .changed(let n): return "\(n) model file changed after it was verified"
    }
  }
}

/// A last check, right before a model is loaded: the file on disk must still be the one that was verified.
///
/// `ModelManager` hashes each file once and records its size, mtime, ctime and inode in `.verified.json`. This compares the
/// file with that record (one `lstat`, no reading). If it differs, or there is no record, the file is hashed again
/// and loaded only when the hash matches the manifest; a replaced or edited file is refused.
public enum ModelIntegrity {
  private static let lock = NSLock()

  /// Throws `ModelIntegrityError` unless `file` is a regular file (not a symlink) whose SHA-256 matches the manifest.
  /// - Parameters:
  ///   - file: the model file about to load (under `modelsDirectory`).
  ///   - modelsDirectory: the folder `ModelManager` installs into; it holds `.verified.json`.
  ///   - manifest: nil uses the bundled `models.json`.
  public static func verifyBeforeLoad(_ file: URL, modelsDirectory: URL, manifest: ModelManifest? = nil) throws {
    let manifest = try manifest ?? ModelManifest.bundled()
    guard let entry = manifest.entries.first(where: {
      modelsDirectory.appendingPathComponent($0.relativePath).path == file.path
    }) else { throw ModelIntegrityError.notInManifest(file.lastPathComponent) }
    let name = entry.id
    guard let id = ModelFiles.identity(of: file) else { throw ModelIntegrityError.missing(name) }
    guard entry.isPinned, let bytes = entry.bytes else {
      #if DEBUG
      return  // development: an unpinned entry is only checked for being a regular file
      #else
      throw ModelIntegrityError.notPinned(name)
      #endif
    }
    guard id.size == bytes else { throw ModelIntegrityError.changed(name) }

    lock.lock()
    defer { lock.unlock() }
    var stamps = ModelFiles.StampFile(directory: modelsDirectory)
    if let s = stamps.stamps[entry.relativePath], s.sha256 == entry.sha256, s.matches(id) { return }

    // The file differs from the record: read it again.
    guard let digest = try? ModelFiles.sha256(ofFileAt: file), digest == entry.sha256,
          ModelFiles.identity(of: file) == id  // and was not swapped while it was being read
    else { throw ModelIntegrityError.changed(name) }
    stamps.stamps[entry.relativePath] = .init(id, sha256: entry.sha256)
    stamps.save()
  }
}
