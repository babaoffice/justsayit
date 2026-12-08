import Foundation

/// "Words" for the stats:
/// - every Han character and every kana counts as one word (Chinese, Japanese);
/// - every run of letters or digits in other scripts counts as one, apostrophes and hyphens inside it stay inside.
///   That includes Korean: Hangul is written with spaces, so it counts words, not syllables;
/// - Thai, Lao, Khmer and Myanmar have no spaces between words, so the letter clusters are counted and divided by
///   about 5 (an average word) as an estimate.
enum WordCount {
  static func count(_ text: String) -> Int {
    var n = 0
    var inWord = false
    var clusters = 0
    for u in text.unicodeScalars {
      if isCJK(u) {
        n += 1
        inWord = false
      } else if isUnspaced(u) {
        if u.properties.generalCategory != .nonspacingMark { clusters += 1 }   // marks sit on a letter: same cluster
        inWord = false
      } else if CharacterSet.alphanumerics.contains(u) {
        if !inWord { n += 1; inWord = true }
      } else if inWord && (u == "'" || u == "\u{2019}" || u == "-") {
        continue
      } else {
        inWord = false
      }
    }
    if clusters > 0 { n += max(1, Int((Double(clusters) / 5).rounded())) }
    return n
  }

  /// Han ideographs and kana: one word each.
  private static func isCJK(_ u: Unicode.Scalar) -> Bool {
    switch u.value {
    case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F,   // ideographs
         0x3040...0x30FF:                                                        // hiragana, katakana
      return true
    default:
      return false
    }
  }

  /// Scripts written without spaces between words: Thai, Lao, Khmer (and its symbols), Myanmar (and its extensions).
  private static func isUnspaced(_ u: Unicode.Scalar) -> Bool {
    switch u.value {
    case 0x0E00...0x0EFF, 0x1780...0x17FF, 0x19E0...0x19FF, 0x1000...0x109F, 0xA9E0...0xA9FF, 0xAA60...0xAA7F:
      return true
    default:
      return false
    }
  }
}
