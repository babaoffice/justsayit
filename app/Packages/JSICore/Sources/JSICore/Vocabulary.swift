import Foundation

/// The user's own words (names, products) that the speech and cleanup models should spell exactly.
/// Stored one per line in `vocab.txt` inside the support folder.
public enum Vocabulary {
  /// What a new `vocab.txt` starts with.
  public static let defaultText = "JustSayIt\nClaude\nClaude Code\nChatDaddy\nWhatsApp\n"

  /// At most this many words are used, and each is cut to `maxWordLength` characters,
  /// so a runaway file cannot blow up every prompt.
  public static let maxWords = 150
  public static let maxWordLength = 80
  /// `vocab.txt` is read only up to this size; the rest of a bigger file is ignored.
  public static let maxFileBytes = 128 * 1024

  /// Reads the vocabulary from `<directory>/vocab.txt`, creating the folder (mode 0700) and the file
  /// (mode 0600, with the default words) if missing. Blank lines are skipped and whitespace is trimmed.
  ///
  /// - Parameter directory: the support folder; defaults to `~/Library/Application Support/JustSayIt`.
  ///   Tests pass a temporary folder.
  public static func load(directory: URL = JSIPaths.supportDirectory) throws -> [String] {
    let file = directory.appendingPathComponent("vocab.txt")
    if !FileManager.default.fileExists(atPath: file.path) {
      try JSIPaths.ensurePrivateDirectory(directory)
      try writePrivate(defaultText, to: file)
    }
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    var data = try handle.read(upToCount: maxFileBytes) ?? Data()
    // A file that was cut at the limit ends in a half line (maybe half a character): keep whole lines only.
    if data.count == maxFileBytes, try handle.read(upToCount: 1)?.isEmpty == false,
       let nl = data.lastIndex(of: 0x0A) {
      data = data.prefix(upTo: nl)
    }
    let text = String(decoding: data, as: UTF8.self)  // invalid bytes become U+FFFD, like errors="replace"
    return parse(text)
  }

  /// Splits vocabulary text into words (trimmed, non-empty, length- and count-limited).
  public static func parse(_ text: String) -> [String] {
    let words = text.split(whereSeparator: \.isNewline)
      .map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxWordLength)) }
      .filter { !$0.isEmpty }
    return Array(words.prefix(maxWords))
  }

  /// Writes a file only this user can read, atomically (it never exists with looser permissions).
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
