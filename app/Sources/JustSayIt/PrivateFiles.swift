import Foundation
import JSICore

/// Makes the app's own folder private to this user, every launch: the support folder and the models folder (and its
/// sub-folders) mode 0700, `vocab.txt` and the model check cache `.verified.json` mode 0600. The models folder is also
/// left out of backups (Time Machine): models can be downloaded again, and 3 GB of them has no place in a backup. The folders JSICore
/// creates are already 0700; this also repairs older copies (v0.2 left some 0644/0755) and an outside `chmod`.
/// Never follows a symlink and never touches something another user owns.
enum PrivateFiles {
  static func tighten() {
    let support = JSIPaths.supportDirectory
    let models = JSIPaths.modelsDirectory
    fix(support, dir: true)
    fix(models, dir: true)
    excludeFromBackup(models)
    fix(support.appendingPathComponent("vocab.txt"), dir: false)
    fix(support.appendingPathComponent("history.json"), dir: false)
    fix(support.appendingPathComponent("stats.json"), dir: false)
    fix(models.appendingPathComponent(".verified.json"), dir: false)
    if let subs = try? FileManager.default.contentsOfDirectory(atPath: models.path) {
      for s in subs where !s.hasPrefix(".") { fix(models.appendingPathComponent(s), dir: true) }   // dirs only: files are skipped
    }
  }

  /// Sets 0700 (dir) or 0600 (file) when the entry is ours, of the right kind, and looser than that.
  private static func fix(_ url: URL, dir: Bool) {
    var st = stat()
    guard lstat(url.path, &st) == 0, st.st_uid == getuid() else { return }   // lstat: a symlink is not followed
    let kind = st.st_mode & S_IFMT
    guard kind == (dir ? S_IFDIR : S_IFREG) else { return }
    let want: mode_t = dir ? 0o700 : 0o600
    guard st.st_mode & 0o7777 != want else { return }
    _ = fchmodat(AT_FDCWD, url.path, want, AT_SYMLINK_NOFOLLOW)
  }

  /// Marks a folder of ours as "not in backups". Same safety as `fix`: only our own real folder, never a symlink.
  private static func excludeFromBackup(_ url: URL) {
    var st = stat()
    guard lstat(url.path, &st) == 0, st.st_uid == getuid(), (st.st_mode & S_IFMT) == S_IFDIR else { return }
    var u = url
    var v = URLResourceValues()
    v.isExcludedFromBackup = true
    try? u.setResourceValues(v)
  }

  /// Keeps an unreadable store file aside (still private) instead of overwriting it with an empty one:
  /// `<name>.unreadable.json`, or `<name>.unreadable-<unix time>[-n].json` when that name is already taken, so an
  /// earlier copy is never replaced. `history.json` -> `history.unreadable.json`.
  static func moveAsideUnreadable(_ file: URL) {
    let dir = file.deletingLastPathComponent()
    let stem = file.deletingPathExtension().lastPathComponent
    let fm = FileManager.default
    var aside = dir.appendingPathComponent("\(stem).unreadable.json")
    if lstatExists(aside) {
      let ts = Int(Date().timeIntervalSince1970)
      var n = 0
      repeat {
        aside = dir.appendingPathComponent("\(stem).unreadable-\(ts)\(n == 0 ? "" : "-\(n)").json")
        n += 1
      } while lstatExists(aside) && n < 1000
    }
    try? fm.moveItem(at: file, to: aside)
  }

  private static func lstatExists(_ url: URL) -> Bool {
    var st = stat()
    return lstat(url.path, &st) == 0
  }

  /// What `readCapped` found.
  enum ReadResult { case missing, tooLarge, data(Data) }

  /// Reads a regular file, at most `maxBytes`. A symlink or anything but a regular file counts as missing; a bigger
  /// file is `tooLarge` and is not read into memory.
  static func readCapped(_ file: URL, maxBytes: Int) -> ReadResult {
    let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { return .missing }
    defer { close(fd) }
    var st = stat()
    guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return .missing }
    guard st.st_size <= off_t(maxBytes) else { return .tooLarge }
    var data = Data()
    var buf = [UInt8](repeating: 0, count: 64 << 10)
    while data.count <= maxBytes {
      let n = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
      if n < 0 { if errno == EINTR { continue }; return .missing }
      if n == 0 { break }
      data.append(contentsOf: buf[0..<n])
    }
    return data.count > maxBytes ? .tooLarge : .data(data)
  }

  /// Writes `text` to `file` so that it never exists with looser permissions than 0600: a temporary file with a
  /// random name, created exclusively (`O_EXCL`, never through a symlink) with mode 0600 in the same folder, written
  /// in full, flushed to the disk, then an atomic rename. The temporary file is removed on any error.
  /// `excludeFromBackup` marks the file as not part of Time Machine backups; it is set on the temporary file before the
  /// rename, so the final file never exists without it. Same pattern as JSICore's `StampFile.save`.
  static func writePrivate(_ text: String, to file: URL, excludeFromBackup: Bool = false) throws {
    let dir = file.deletingLastPathComponent()
    let random = String(UInt64.random(in: .min ... .max), radix: 16)
    let tmp = dir.appendingPathComponent(".\(file.lastPathComponent).\(random).tmp")
    let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    var failure: Int32 = 0
    let bytes = Array(text.utf8)
    var off = 0
    while off < bytes.count {
      let n = bytes.withUnsafeBytes { write(fd, $0.baseAddress!.advanced(by: off), $0.count - off) }
      if n < 0 { if errno == EINTR { continue }; failure = errno; break }
      if n == 0 { failure = EIO; break }
      off += n
    }
    // F_FULLFSYNC asks the drive itself to flush; a file system that cannot falls back to plain fsync.
    if failure == 0, fcntl(fd, F_FULLFSYNC) != 0, fsync(fd) != 0 { failure = errno }
    close(fd)
    if failure == 0, excludeFromBackup {
      var u = tmp
      var v = URLResourceValues()
      v.isExcludedFromBackup = true
      do { try u.setResourceValues(v) } catch { failure = EIO }
    }
    if failure == 0, rename(tmp.path, file.path) != 0 { failure = errno }
    if failure != 0 {
      unlink(tmp.path)
      throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
    }
  }
}
