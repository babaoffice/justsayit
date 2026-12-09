import Foundation

/// Where JustSayIt keeps its files on disk.
public enum JSIPaths {
  /// `~/Library/Application Support/JustSayIt` (private to the user, mode 0700 once created).
  ///
  /// A bare development binary (`swift run`, `.build/release/JustSayIt`, self-checks: no bundle identifier) uses
  /// `JustSayIt-Dev` instead, so it can never read, prune or sweep the real history, stats or recordings. It still uses
  /// the real models (`modelsDirectory`). `JSI_REAL_DATA=1` opts a dev binary into the real folder on purpose.
  public static var supportDirectory: URL {
    #if os(macOS)
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support/" + (usesDevData ? "JustSayIt-Dev" : "JustSayIt"), isDirectory: true)
    #else
    // iOS: the app's own sandbox (`homeDirectoryForCurrentUser` does not exist there).
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("JustSayIt", isDirectory: true)
    #endif
  }

  /// `<support>/models`, where `ModelManager` installs the downloaded model files.
  public static var modelsDirectory: URL {
    #if os(macOS)
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support/JustSayIt/models", isDirectory: true)
    #else
    supportDirectory.appendingPathComponent("models", isDirectory: true)
    #endif
  }

  /// True for a development binary with no bundle (see `supportDirectory`).
  public static var usesDevData: Bool {
    #if os(macOS)
    Bundle.main.bundleIdentifier == nil && ProcessInfo.processInfo.environment["JSI_REAL_DATA"] != "1"
    #else
    false
    #endif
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
