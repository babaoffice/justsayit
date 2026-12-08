import Foundation

/// "Words" for the stats: every CJK character (Chinese, Japanese kana, Korean) counts as one word, and every run of
/// letters or digits in other scripts counts as one (apostrophes and hyphens inside a word stay inside it).
enum WordCount {
  static func count(_ text: String) -> Int {
    var n = 0
    var inWord = false
    for u in text.unicodeScalars {
      if isCJK(u) {
        n += 1
        inWord = false
      } else if CharacterSet.alphanumerics.contains(u) {
        if !inWord { n += 1; inWord = true }
      } else if inWord && (u == "'" || u == "\u{2019}" || u == "-") {
        continue
      } else {
        inWord = false
      }
    }
    return n
  }

  private static func isCJK(_ u: Unicode.Scalar) -> Bool {
    switch u.value {
    case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F,   // ideographs
         0x3040...0x30FF,                                                        // hiragana, katakana
         0xAC00...0xD7AF:                                                        // hangul
      return true
    default:
      return false
    }
  }
}
