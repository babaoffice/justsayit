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

  /// What the file system says about one file. Taken with `lstat`, so a symlink is never followed (and never accepted).
  struct FileIdentity: Equatable {
    var size: Int64
    var mtimeNs: Int64
    /// Inode change time. Unlike mtime it cannot be set back by the file's owner, so a swap that keeps size and
    /// mtime still shows up here.
    var ctimeNs: Int64
    var inode: UInt64
  }

  /// Size, mtime, ctime and inode of a regular file, or nil if it is missing, a symlink, or anything but a regular file.
  static func identity(of url: URL) -> FileIdentity? {
    var st = stat()
    guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
    func ns(_ t: timespec) -> Int64 { Int64(t.tv_sec) * 1_000_000_000 + Int64(t.tv_nsec) }
    return FileIdentity(size: Int64(st.st_size), mtimeNs: ns(st.st_mtimespec), ctimeNs: ns(st.st_ctimespec),
                        inode: UInt64(st.st_ino))
  }

  /// What was true of a file when its hash last matched the manifest.
  /// `ctimeNs` and `inode` are optional so that a stamp file written by an older version still decodes; such a stamp
  /// never matches, which costs one re-hash.
  struct Stamp: Codable, Equatable {
    var size: Int64
    var mtimeNs: Int64
    var sha256: String
    var ctimeNs: Int64?
    var inode: UInt64?

    init(size: Int64, mtimeNs: Int64, sha256: String, ctimeNs: Int64? = nil, inode: UInt64? = nil) {
      self.size = size; self.mtimeNs = mtimeNs; self.sha256 = sha256; self.ctimeNs = ctimeNs; self.inode = inode
    }

    init(_ id: FileIdentity, sha256: String) {
      self.init(size: id.size, mtimeNs: id.mtimeNs, sha256: sha256, ctimeNs: id.ctimeNs, inode: id.inode)
    }

    /// True when the file is still the one that was hashed: same size, mtime, ctime and inode.
    func matches(_ id: FileIdentity) -> Bool {
      size == id.size && mtimeNs == id.mtimeNs && ctimeNs == id.ctimeNs && inode == id.inode
    }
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
      // Created with mode 0600 from the first byte (never world-readable, even for a moment), then moved into place.
      unlink(tmp.path)
      let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
      guard fd >= 0 else { return }
      var ok = true
      data.withUnsafeBytes { raw in
        var off = 0
        while off < raw.count {
          let n = write(fd, raw.baseAddress!.advanced(by: off), raw.count - off)
          if n <= 0 { ok = false; break }
          off += n
        }
      }
      if ok { ok = fsync(fd) == 0 }
      close(fd)
      if ok, rename(tmp.path, url.path) == 0 { return }
      unlink(tmp.path)
    }
  }

  /// Atomically moves `from` onto `to` (same folder, so same volume).
  static func atomicMove(_ from: URL, to: URL) throws {
    if rename(from.path, to.path) != 0 {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  }
}
