import Foundation

// MARK: - English re-route

/// Latin letters as a share of all letters that are Latin or Chinese (0 when there are none).
public func latinShare(_ text: String) -> Double {
  var latin = 0, han = 0
  for u in text.unicodeScalars {
    switch u.value {
    case 0x41...0x5A, 0x61...0x7A: latin += 1
    case 0x4E00...0x9FFF, 0x3400...0x4DBF: han += 1
    default: break
    }
  }
  return latin + han == 0 ? 0 : Double(latin) / Double(latin + han)
}

/// True when English speech may have been sent to the Chinese recogniser, so Whisper should also try English:
/// English is one of the languages the speaker uses, and either the Chinese recogniser's text is mostly Latin
/// letters, or the Chinese languages together are below `chineseProbCeiling` of Whisper's language probabilities,
/// or English alone reaches `englishProbFloor`.
/// Clips that are clearly Cantonese (Chinese group ≥ the ceiling) never pay for the second run.
public func shouldTryEnglish(chineseText: String, chineseProb: Float, englishProb: Float = 0, englishAllowed: Bool) -> Bool {
  guard englishAllowed else { return false }
  return latinShare(chineseText) >= RerouteRule.latinShareFloor || chineseProb < RerouteRule.chineseProbCeiling
    || englishProb >= RerouteRule.englishProbFloor
}

/// The numbers behind the re-route, in one place so a test can pin them.
public enum RerouteRule {
  /// SenseVoice text with at least this share of Latin letters is "mostly English".
  public static let latinShareFloor = 0.6
  /// The Chinese languages must reach this much of Whisper's language probability to skip the English try.
  public static let chineseProbCeiling: Float = 0.6
  /// Or Whisper gives English at least this much: Cantonese speech with English words in it scores 0.00 to 0.03,
  /// an English sentence read with a Cantonese accent can score 0.07 while the Chinese group is still 0.9.
  public static let englishProbFloor: Float = 0.05
  /// Whisper's English text must have at least this average token log-probability (0 = certain) to win.
  public static let minEnglishLogProb = -0.55
  /// ... and be at least this much Latin (a Whisper English pass over Cantonese speech writes a translation or nonsense).
  public static let minEnglishLatinShare = 0.9
  /// ... and Whisper must give English at least this probability.
  public static let minEnglishProb: Float = 0.2
}

/// Chooses between the Chinese recogniser's text and Whisper's English text for one clip.
/// English wins only when all three hold: Whisper itself rates English at least `minEnglishProb`, the English text is
/// (almost) pure Latin, and Whisper is confident in it (`minEnglishLogProb`). Otherwise the Chinese text stays,
/// so Cantonese with English words in it is never replaced by a translation.
public func preferEnglish(englishText: String, englishLogProb: Double, englishProb: Float) -> Bool {
  guard !englishText.isEmpty else { return false }
  return englishProb >= RerouteRule.minEnglishProb
    && latinShare(englishText) >= RerouteRule.minEnglishLatinShare
    && englishLogProb >= RerouteRule.minEnglishLogProb
}

// MARK: - Written-mode guard

/// Words that cleanup may drop without losing meaning.
private let droppableWords: Set<String> = ["um", "uh", "er", "erm", "hmm", "ok", "okay", "yeah", "like"]

private func latinWords(_ s: String) -> [String] {
  var out: [String] = [], cur = ""
  for u in s.unicodeScalars {
    if (0x41...0x5A).contains(u.value) || (0x61...0x7A).contains(u.value) || (0x30...0x39).contains(u.value) {
      cur.unicodeScalars.append(u)
    } else if !cur.isEmpty { out.append(cur.lowercased()); cur = "" }
  }
  if !cur.isEmpty { out.append(cur.lowercased()) }
  return out.filter { $0.count >= 2 || $0.contains { $0.isNumber } }
}

/// The check for written (書面語) output: it may change the Chinese wording, but never the content.
/// `source` is the recogniser's text, `written` what the cleanup model returned, `vocab` the user's own words.
/// Rejected when (a) an English word, name or number in the source is missing from the output (a word the speaker
/// repeated only has to appear once; um / uh / ok may go; a misheard word may become a vocabulary word),
/// (b) the output has an English word the source does not have and that is not in the vocabulary (an added label or
/// a translation), or (c) the output is much longer or shorter than the source (0.6 to 1.35 of its length; plain
/// `looksSafe` allows 0.5 to 1.6).
public func writtenKeepsContent(source: String, written: String, vocab: [String] = []) -> Bool {
  let s = inverseTextNormalize(withoutLayout(source)), w = inverseTextNormalize(withoutLayout(written))
  let sw = latinWords(s), ww = Set(latinWords(w))
  let sset = Set(sw)
  let known = Set(vocab.flatMap { latinWords($0) })
  let missing = sset.filter { !ww.contains($0) && !droppableWords.contains($0) }
  let added = ww.filter { !sset.contains($0) && $0.count >= 3 }
  if added.contains(where: { !known.contains($0) }) { return false }
  if missing.count > added.count { return false }
  let c = w.unicodeScalars.count, r = max(1, s.unicodeScalars.count)
  return 100 * c >= 60 * r && 100 * c <= 135 * r
}
