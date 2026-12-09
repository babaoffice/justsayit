import UIKit

/// Spelling help for the keyboard: UITextChecker (completions + corrections) and the user's text-replacement shortcuts
/// and names from `requestSupplementaryLexicon`. English only. Light on memory: the checker is created on first use and
/// the lexicon keeps at most `maxLexicon` entries.
final class Suggestions {
  private let language = "en_US"
  private lazy var checker = UITextChecker()
  private var shortcuts: [String: String] = [:]   // "omw" -> "On my way!"
  private var names: [String] = []                // words from contacts and the user's dictionary
  private static let maxLexicon = 1500

  func load(_ lexicon: UILexicon) {
    var s: [String: String] = [:]
    var n: [String] = []
    for e in lexicon.entries.prefix(Self.maxLexicon) {
      if e.userInput.lowercased() == e.documentText.lowercased() { n.append(e.documentText) }
      else { s[e.userInput.lowercased()] = e.documentText }
    }
    shortcuts = s; names = n
  }

  /// The letters (and apostrophes) typed since the last space or symbol, from the text before the cursor.
  static func currentWord(in before: String?) -> String {
    guard let before else { return "" }
    var out = ""
    for ch in before.reversed() {
      if ch.isLetter || ch == "'" || ch == "\u{2019}" { out.append(ch) } else { break }
    }
    return String(out.reversed())
  }

  struct Slot { var title: String; var insert: String }

  /// Up to three slots for the strip, in the order they are shown: [left, middle (the likely one), right].
  /// When the typed word is misspelled, the best correction takes the middle and the typed word goes left, in quotes,
  /// as the "keep what I typed" choice (like the system strip).
  func slots(for word: String) -> [Slot] {
    guard !word.isEmpty else { return [] }
    let lower = word.lowercased()
    var candidates: [String] = []
    func add(_ s: String) { if !s.isEmpty && s != word && !candidates.contains(where: { $0.caseInsensitiveCompare(s) == .orderedSame }) { candidates.append(s) } }

    if let sc = shortcuts[lower] { add(sc) }
    let range = NSRange(location: 0, length: word.utf16.count)
    let misspelled = checker.rangeOfMisspelledWord(in: word, range: range, startingAt: 0, wrap: false, language: language).location != NSNotFound
    if misspelled, let g = checker.guesses(forWordRange: range, in: word, language: language) { g.prefix(2).forEach(add) }
    if let c = checker.completions(forPartialWordRange: range, in: word, language: language) { c.prefix(3).forEach(add) }
    for n in names where n.lowercased().hasPrefix(lower) && n.count > word.count { add(n); if candidates.count > 4 { break } }
    let best = candidates.prefix(3).map { Self.matchCase($0, to: word) }

    if misspelled || shortcuts[lower] != nil {
      var out = [Slot(title: "\u{201C}\(word)\u{201D}", insert: word)]
      out += best.prefix(2).map { Slot(title: $0, insert: $0) }
      return out
    }
    return [Slot(title: word, insert: word)] + best.prefix(2).map { Slot(title: $0, insert: $0) }
  }

  /// What space should turn the typed word into, or nil to leave it. Conservative: a shortcut from the user's
  /// replacements, or a clear one-word spelling fix (3+ letters, small edit distance, not a name or an ALL-CAPS word).
  func autocorrection(for word: String) -> String? {
    guard word.count >= 2 else { return nil }
    if let sc = shortcuts[word.lowercased()] { return sc }
    guard word.count >= 3, word != word.uppercased() else { return nil }
    let range = NSRange(location: 0, length: word.utf16.count)
    guard checker.rangeOfMisspelledWord(in: word, range: range, startingAt: 0, wrap: false, language: language).location != NSNotFound,
          let guess = checker.guesses(forWordRange: range, in: word, language: language)?.first,
          !guess.contains(" "), Self.distance(word.lowercased(), guess.lowercased()) <= 2
    else { return nil }
    return Self.matchCase(guess, to: word)
  }

  static func matchCase(_ s: String, to word: String) -> String {
    guard let f = word.first, f.isUppercase, !s.isEmpty else { return s }
    return word.count > 1 && word == word.uppercased() ? s.uppercased() : s.prefix(1).uppercased() + s.dropFirst()
  }

  /// Levenshtein distance, for short words only.
  static func distance(_ a: String, _ b: String) -> Int {
    let a = Array(a), b = Array(b)
    if a.isEmpty { return b.count }
    if b.isEmpty { return a.count }
    var prev = Array(0...b.count)
    for i in 1...a.count {
      var cur = [i] + Array(repeating: 0, count: b.count)
      for j in 1...b.count {
        cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
      }
      prev = cur
    }
    return prev[b.count]
  }
}
