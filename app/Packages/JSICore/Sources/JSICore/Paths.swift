import Foundation

/// Where JustSayIt keeps its files on disk.
public enum JSIPaths {
  /// `~/Library/Application Support/JustSayIt` (private to the user, mode 0700 once created).
  public static var supportDirectory: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support/JustSayIt", isDirectory: true)
  }

  /// `<support>/models`, where `ModelManager` installs the downloaded model files.
  public static var modelsDirectory: URL {
    supportDirectory.appendingPathComponent("models", isDirectory: true)
  }

  /// Creates `url` (and missing parents) as a directory with mode 0700 and tightens it if it is looser.
  static func ensurePrivateDirectory(_ url: URL) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: url, withIntermediateDirectories: true,
                           attributes: [.posixPermissions: 0o700])
    if let perms = (try? fm.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int,
       perms & 0o077 != 0 {
      try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }
  }
}
