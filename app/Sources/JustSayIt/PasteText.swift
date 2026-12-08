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
    // Editors with an integrated terminal. We cannot tell the editor pane from the terminal pane, so they get the
    // terminal rule everywhere (a dictated line break becomes a space): safe, at the price of no line breaks in the editor.
    "com.microsoft.vscode", "com.microsoft.vscodeinsiders", "com.vscodium",
    "dev.zed.zed", "dev.zed.zed-preview",
  ]

  static func isTerminal(bundleID: String?) -> Bool {
    guard let id = bundleID?.lowercased(), !id.isEmpty else { return false }
    return terminalBundleIDs.contains(id) || id.hasPrefix("dev.warp.") || id.contains("bobterm") || id.contains("babaterm")
      || id.hasPrefix("com.microsoft.vscode")   // VS Code, Insiders, other channels
      || id.hasPrefix("com.todesktop.")         // Cursor (com.todesktop.230313mzl4w4u92); every ToDesktop-built app gets the rule too
      || id.hasPrefix("dev.zed.")               // Zed, Zed Preview
  }

  // MARK: where a paste may go (pure, no Accessibility calls: the real AX reading is in `Paster.focusState`)

  /// What the focused UI element is, as far as pasting is concerned.
  enum Focus: Equatable { case editable, notEditable, secure, unknown }

  /// Classifies the focused element from what Accessibility reported about it. When unsure the answer is `.unknown`,
  /// and `.unknown` pastes: Electron / Chromium apps (WhatsApp, Slack, VS Code, Chrome pages) often report nothing,
  /// or only a window / web area, even while a text box has the focus.
  /// - `.secure`: its subrole is `AXSecureTextField` (a password box), or Accessibility told us nothing about it (no
  ///   role) while some app has turned on secure keyboard input (`IsSecureEventInputEnabled()`; that is what a
  ///   password field in a browser, Terminal's "Secure Keyboard Entry" and `sudo` prompts do).
  /// - A known role never becomes `.secure` from the secure-input flag alone: another app holding it (a terminal with
  ///   Secure Keyboard Entry) must not block pasting everywhere.
  /// - `.notEditable`: only an explicit list of clearly non-text roles, or no focused element at all in Finder / Dock
  ///   (the desktop). `frontBundleID` is the app in front.
  static func classifyFocus(role: String?, subrole: String?, valueSettable: Bool, secureEventInput: Bool,
                            frontBundleID: String? = nil) -> Focus {
    if subrole == "AXSecureTextField" { return .secure }
    guard let role, !role.isEmpty else {
      if secureEventInput { return .secure }
      return desktopApps.contains(frontBundleID?.lowercased() ?? "") ? .notEditable : .unknown
    }
    if ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role) { return .editable }
    if valueSettable { return .editable }
    // Roles that are clearly not a place to type. Everything else (window, scroll area, web area, group, custom
    // views, application) stays unknown, which pastes.
    let never: Set<String> = ["AXButton", "AXStaticText", "AXImage", "AXList", "AXRow", "AXTable", "AXOutline",
                              "AXToolbar", "AXMenuItem", "AXMenuBarItem", "AXMenu", "AXMenuBar", "AXCheckBox",
                              "AXRadioButton", "AXTabGroup", "AXSplitGroup", "AXColumn", "AXSlider", "AXPopUpButton",
                              "AXDockItem"]
    return never.contains(role) ? .notEditable : .unknown
  }

  /// Apps whose "no focused element" really means the desktop / Dock (nothing to type into).
  static let desktopApps: Set<String> = ["com.apple.finder", "com.apple.dock", "com.apple.loginwindow"]

  /// What a dictation does at the end. Order matters: a password field wins over everything (nothing is pasted, the
  /// clipboard is not touched, the text is not saved); then missing Accessibility (the clipboard is not touched either,
  /// the card's Copy does the copying); then "no text box" (a terminal is never judged by this).
  enum PasteDecision: Equatable { case secure, noAccessibility, noTarget, paste }

  static func decide(focus: Focus, trusted: Bool, terminal: Bool) -> PasteDecision {
    if focus == .secure { return .secure }
    if !trusted { return .noAccessibility }
    if !terminal, focus == .notEditable { return .noTarget }
    return .paste
  }

  /// How long the old clipboard waits before it is put back after a paste. Slow targets read the pasteboard late
  /// (Electron / Chromium / Firefox apps do it after the key press went through their own process), so they get
  /// 1.5 s; native AppKit apps read it at once and keep 0.6 s. `frameworks` are the names inside the app's
  /// `Contents/Frameworks`; an app we can't look into counts as non-native.
  static func restoreDelay(bundleID: String?, frameworks: [String]?) -> TimeInterval {
    let id = bundleID?.lowercased() ?? ""
    guard !id.isEmpty, let frameworks else { return 1.5 }
    if ["org.mozilla.", "com.google.chrome", "com.microsoft.edgemac", "com.brave.", "company.thebrowser.", "org.chromium.",
        "com.operasoftware.", "com.vivaldi."].contains(where: { id.hasPrefix($0) }) { return 1.5 }
    let slow = ["electron", "chromium", "chrome framework", "qtcore", "qtgui", "java", "jdk", "flutter"]
    if frameworks.contains(where: { f in let n = f.lowercased(); return slow.contains(where: { n.contains($0) }) }) { return 1.5 }
    return 0.6
  }

  /// How long a copy made by the card / menu / History stays on the clipboard if nothing else is copied.
  static let copyClearDelay: TimeInterval = 90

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
