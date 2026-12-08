import Foundation
import JSICore

/// Makes the app's own folder private to this user, every launch: the support folder and the models folder (and its
/// sub-folders) mode 0700, `vocab.txt` and the model check cache `.verified.json` mode 0600. The folders JSICore
/// creates are already 0700; this also repairs older copies (v0.2 left some 0644/0755) and an outside `chmod`.
/// Never follows a symlink and never touches something another user owns.
enum PrivateFiles {
  static func tighten() {
    let support = JSIPaths.supportDirectory
    let models = JSIPaths.modelsDirectory
    fix(support, dir: true)
    fix(models, dir: true)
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

  /// Writes `text` to `file` so that it never exists with looser permissions than 0600: a temporary file made with
  /// mode 0600 in the same folder, then an atomic rename. Same format and mode as JSICore's own writer.
  static func writePrivate(_ text: String, to file: URL) throws {
    let tmp = file.deletingLastPathComponent()
      .appendingPathComponent(".\(file.lastPathComponent).\(ProcessInfo.processInfo.processIdentifier).tmp")
    try? FileManager.default.removeItem(at: tmp)
    guard FileManager.default.createFile(atPath: tmp.path, contents: Data(text.utf8),
                                         attributes: [.posixPermissions: 0o600]) else {
      throw CocoaError(.fileWriteUnknown)
    }
    if rename(tmp.path, file.path) != 0 {
      try? FileManager.default.removeItem(at: tmp)
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
  }
}
