import Foundation

/// What text may be sent to the focused app, and in which shape. Pure functions (no AppKit), so they can be
/// compiled and tested on their own.
enum PasteText {
  /// Terminal apps (lowercased bundle IDs). A line break pasted into one without bracketed-paste support runs
  /// as Return: a dictated "ls newline rm -rf x" would execute. Unknown terminals are covered by `isTerminal`'s
  /// name checks.
  static let terminalBundleIDs: Set<String> = [
    "com.apple.terminal",
    "com.googlecode.iterm2",
    "tech.bobterm.app",            // BabaTerm (called BobTerm before 0.9.0; the bundle ID kept the old name)
    "dev.warp.warp-stable", "dev.warp.warp",
    "com.mitchellh.ghostty",
    "net.kovidgoyal.kitty",
    "org.alacritty", "io.alacritty",
    "com.github.wez.wezterm",
    "co.zeit.hyper",
    "org.tabby",
    "com.raphaelamorim.rio",
    "com.termius-dmg.mac",
  ]

  static func isTerminal(bundleID: String?) -> Bool {
    guard let id = bundleID?.lowercased(), !id.isEmpty else { return false }
    return terminalBundleIDs.contains(id) || id.hasPrefix("dev.warp.") || id.contains("bobterm") || id.contains("babaterm")
  }

  /// Only plain text may go to the focused app: no control characters (escape sequences, NUL), no invisible
  /// right-to-left overrides that make text read differently from what it is, no zero-width or "tag" characters
  /// that hide text. Line breaks (CR, CR LF, NEL, LS, PS, VT, FF) become "\n"; "\n" and tab stay here (`forTarget` decides).
  /// ZWNJ / ZWJ (U+200C / U+200D) stay: Persian, Indic scripts and emoji sequences need them.
  static func plain(_ text: String) -> String {
    var out = String.UnicodeScalarView()
    var afterCR = false
    for u in text.unicodeScalars {
      defer { afterCR = (u.value == 0x0D) }
      switch u.value {
      case 0x0A: if !afterCR { out.append(u) }                       // CR LF is one line break
      case 0x09: out.append(u)
      case 0x0D, 0x0B, 0x0C, 0x85, 0x2028, 0x2029: out.append("\n")   // other line breaks become "\n", never glue words
      case 0x00...0x1F, 0x7F...0x9F: break                           // C0, DEL, C1
      case 0x061C, 0x180E: break                                     // Arabic letter mark, Mongolian vowel separator
      case 0x200B, 0x200E, 0x200F: break                             // zero-width space, LRM, RLM
      case 0x202A...0x202E, 0x2066...0x2069: break                   // bidi embeddings, overrides, isolates
      case 0x2060...0x2064: break                                    // word joiner, invisible operators
      case 0xFEFF, 0xFFF9...0xFFFB: break                            // BOM, interlinear annotations
      case 0xE0000...0xE007F: break                                  // tag characters (invisible text)
      default: out.append(u)
      }
    }
    return String(out)
  }

  /// The text as it is pasted into the app in front.
  /// - Everywhere: no leading or trailing blank space or line breaks (a trailing Return would send a chat message or
  ///   run a shell command).
  /// - In a terminal: every line break and tab becomes one space, so the dictation can never become several commands.
  static func forTarget(_ text: String, terminal: Bool) -> String {
    let t = plain(text).trimmingCharacters(in: .whitespacesAndNewlines)
    guard terminal else { return t }
    let lines = t.split(whereSeparator: { $0 == "\n" || $0 == "\t" })
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
    return lines.joined(separator: " ")
  }
}
