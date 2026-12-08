import CryptoKit
import Foundation

/// File checks used by `ModelManager`: hashing, and the stamp file that remembers a file was verified.
enum ModelFiles {
  /// SHA-256 of a file as lowercase hex, read in 4 MB pieces so a 3 GB model never sits in memory.
  static func sha256(ofFileAt url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty {
      hasher.update(data: chunk)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }

  /// Size and modification time (nanoseconds) of a file, or nil if it is missing.
  static func identity(of url: URL) -> (size: Int64, mtimeNs: Int64)? {
    var st = stat()
    guard stat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
    return (Int64(st.st_size), Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec))
  }

  /// What was true of a file when its hash last matched the manifest.
  struct Stamp: Codable, Equatable {
    var size: Int64
    var mtimeNs: Int64
    var sha256: String
  }

  /// `<models>/.verified.json`: relative path -> stamp. A file whose size and mtime still match its stamp
  /// is not hashed again, so start-up does not read 3 GB every launch.
  struct StampFile {
    let url: URL
    var stamps: [String: Stamp]

    init(directory: URL) {
      url = directory.appendingPathComponent(".verified.json")
      if let data = try? Data(contentsOf: url),
         let s = try? JSONDecoder().decode([String: Stamp].self, from: data) {
        stamps = s
      } else {
        stamps = [:]
      }
    }

    func save() {
      let enc = JSONEncoder()
      enc.outputFormatting = [.sortedKeys]
      guard let data = try? enc.encode(stamps) else { return }
      let tmp = url.deletingLastPathComponent().appendingPathComponent(".verified.json.tmp")
      if (try? data.write(to: tmp)) != nil { _ = rename(tmp.path, url.path) }
    }
  }

  /// Atomically moves `from` onto `to` (same folder, so same volume).
  static func atomicMove(_ from: URL, to: URL) throws {
    if rename(from.path, to.path) != 0 {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  }
}
