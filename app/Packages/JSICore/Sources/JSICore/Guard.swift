import Foundation

/// Language codes that are handled as Chinese (Traditional output, SenseVoice).
let chineseLanguages: Set<String> = ["zh", "yue"]

/// True when the language code is Chinese or Cantonese.
public func isChinese(_ lang: String) -> Bool { chineseLanguages.contains(lang) }

// MARK: - Routing

/// Picks the language to transcribe as from Whisper's language probabilities.
/// If zh + yue together reach 0.25, returns "yue" or "zh" (whichever is higher; a tie gives "zh"),
/// so SenseVoice can handle Chinese mixed with English. Otherwise returns the most likely language.
/// An empty dictionary gives "en".
public func chooseLanguage(probs: [String: Float]) -> String {
  let zh = probs["zh"] ?? 0
  let yue = probs["yue"] ?? 0
  if zh + yue >= 0.25 { return yue > zh ? "yue" : "zh" }
  // Ties go to the alphabetically first code, so the result never depends on dictionary order.
  return probs.max { a, b in a.value < b.value || (a.value == b.value && a.key > b.key) }?.key ?? "en"
}

/// Like `chooseLanguage(probs:)`, but only picks from the languages the user speaks.
///
/// - An empty `preferred` means Auto: exactly today's behaviour.
/// - `preferred` is ordered: the first language is the Primary one and gets a small prior (`primaryPrior`, 0.10)
///   added to its probability (to the Chinese group's when it is "yue" or "zh") before the comparison below.
/// - Otherwise only codes in `preferred` can win. "zh" and "yue" are compared as one Chinese group (their
///   probabilities are added). The group wins when it has at least as much (prior included) as the best other
///   preferred language, or when its probability reaches 0.25 (as in Auto, so Cantonese mixed with English still
///   goes to SenseVoice). Inside the group: only "yue" preferred gives "yue", only "zh" gives "zh", both give
///   "yue" when yue > zh and "zh" otherwise.
/// - Ties between other languages go to the alphabetically first code. If no preferred language has any
///   probability (or `probs` is empty), the first preferred language is returned.
public let primaryPrior: Float = 0.10

public func chooseLanguage(probs: [String: Float], preferred: [String]) -> String {
  let prefs = LanguagePreference.normalized(preferred)
  if prefs.isEmpty { return chooseLanguage(probs: probs) }
  let hasYue = prefs.contains("yue"), hasZh = prefs.contains("zh")
  func chinese() -> String {
    if hasYue && hasZh { return (probs["yue"] ?? 0) > (probs["zh"] ?? 0) ? "yue" : "zh" }
    return hasYue ? "yue" : "zh"
  }
  func resolved(_ code: String) -> String { chineseLanguages.contains(code) ? chinese() : code }
  let primary = prefs[0]
  func prior(_ code: String) -> Float { code == primary ? primaryPrior : 0 }

  var best: (code: String, mass: Float, raw: Float)?
  for code in prefs where !chineseLanguages.contains(code) {
    let raw = probs[code] ?? 0
    let m = raw + prior(code)
    if let b = best, !(m > b.mass || (m == b.mass && code < b.code)) { continue }
    best = (code, m, raw)
  }
  guard hasYue || hasZh else { return best.map { $0.raw > 0 ? $0.code : resolved(prefs[0]) } ?? "en" }
  let chineseRaw = (probs["zh"] ?? 0) + (probs["yue"] ?? 0)
  let chineseMass = chineseRaw + (chineseLanguages.contains(primary) ? primaryPrior : 0)
  guard let b = best else { return chinese() }
  if chineseRaw == 0 && b.raw == 0 { return resolved(prefs[0]) }
  return chineseRaw >= 0.25 || chineseMass >= b.mass ? chinese() : b.code
}

/// True only for Chinese ("zh") and Cantonese ("yue"): the languages SenseVoice transcribes.
/// Everything else goes to Whisper.
public func usesSenseVoice(_ lang: String) -> Bool { chineseLanguages.contains(lang) }

// MARK: - Cleanup guard

private enum Script: Int, CaseIterable {
  // The order breaks ties, as in the Python version.
  case han, kana, hangul, latin, cyrillic, arabic, thai

  static func of(_ s: Unicode.Scalar) -> Script? {
    switch s.value {
    case 0x4E00...0x9FFF: return .han
    case 0x3040...0x30FF: return .kana
    case 0xAC00...0xD7AF: return .hangul
    case 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F: return .latin
    case 0x0400...0x04FF: return .cyrillic
    case 0x0600...0x06FF: return .arabic
    case 0x0E00...0x0E7F: return .thai
    default: return nil
    }
  }
}

/// The writing system that has the most characters in `s`. Japanese mixes three scripts,
/// so for `japanese` kanji and kana are counted together (as `.han`).
private func mainScript(_ s: String, japanese: Bool) -> Script? {
  var counts = [Int](repeating: 0, count: Script.allCases.count)
  for u in s.unicodeScalars {
    guard var sc = Script.of(u) else { continue }
    if japanese && sc == .kana { sc = .han }
    counts[sc.rawValue] += 1
  }
  var best: Script?
  var bestCount = 0
  for sc in Script.allCases where counts[sc.rawValue] > bestCount {
    best = sc
    bestCount = counts[sc.rawValue]
  }
  return best
}

private func hanCount(_ s: String) -> Int {
  s.unicodeScalars.reduce(0) { Script.of($1) == .han ? $0 + 1 : $0 }
}

/// Rejects cleanups that answered, summarised, translated or rewrote the text instead of fixing it.
///
/// - The length ratio `cleaned / raw` (in Unicode characters) must be within 0.5 to 1.6.
/// - Chinese (zh, yue): the output must still contain Han characters.
/// - Any other language: same main writing system as the raw text, and no new Han characters.
///   For Japanese, hiragana, katakana and kanji count as one script, and kanji may be added
///   (「かいぎ」 -> 「会議」).
public func looksSafe(raw: String, cleaned: String, lang: String) -> Bool {
  if cleaned.isEmpty { return false }
  // 0.5 <= cleaned/raw <= 1.6, in integers so the boundaries are exact. Line breaks and list markers do not count.
  let c = withoutLayout(cleaned).unicodeScalars.count
  let r = max(1, withoutLayout(raw).unicodeScalars.count)
  if 2 * c < r || 5 * c > 8 * r { return false }
  if isChinese(lang) { return hanCount(cleaned) > 0 }
  let ja = lang == "ja"
  if mainScript(raw, japanese: ja) != mainScript(cleaned, japanese: ja) { return false }
  return ja || hanCount(cleaned) <= hanCount(raw)
}
