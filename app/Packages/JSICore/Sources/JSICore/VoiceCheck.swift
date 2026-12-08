import Foundation

/// The optional voice check: read a few fixed sentences, transcribe each with Auto and with the user's languages,
/// and compare with the sentence. Everything here is plain text maths (the recording and the engine are the app's).
public enum VoiceCheck {
  public struct Prompt: Equatable, Sendable, Identifiable {
    /// "yue", "en", ... for a sentence in one language, "mixed" for the Chinese + English one.
    public let kind: String
    public let text: String
    public var id: String { kind }
    /// A hint under the sentence, e.g. "Cantonese".
    public var label: String { kind == "mixed" ? "Mixed" : LanguagePreference.englishName(kind) }
  }

  static let sentences: [String: String] = [
    "yue": "我聽日下晝三點同客開會，記得幫我準備份報價單。",
    "zh": "我明天下午三點和客戶開會，記得幫我準備報價單。",
    "en": "Please send the updated proposal to the client before Friday.",
    "ja": "明日の午後三時にお客様と会議があります。見積書の準備をお願いします。",
    "ko": "내일 오후 세 시에 고객과 회의가 있으니 견적서를 준비해 주세요.",
  ]
  public static let mixedSentence = "今晚 send 份 deck 俾 client，順手 check 埋 GitHub 個 PR。"

  /// The three short prompts for a set of languages (the first is Primary): one in the Primary language, one in the
  /// next language that has a sentence, and the mixed Chinese + English one when the set has both. Languages
  /// without a sentence are skipped; an empty set uses Cantonese + English.
  public static func prompts(for languages: [String]) -> [Prompt] {
    var langs = LanguagePreference.normalized(languages)
    if langs.isEmpty { langs = ["yue", "en"] }
    var out: [Prompt] = []
    for code in langs where sentences[code] != nil {
      out.append(Prompt(kind: code, text: sentences[code]!))
      if out.count == 2 { break }
    }
    if out.isEmpty { out = [Prompt(kind: "en", text: sentences["en"]!)] }
    if langs.contains("en"), langs.contains(where: { chineseLanguages.contains($0) }) {
      out.append(Prompt(kind: "mixed", text: mixedSentence))
    }
    return out
  }

  /// Traditional characters, lower case, letters and digits only: punctuation, spaces and Simplified/Traditional
  /// differences do not count as mistakes.
  public static func normalize(_ text: String) -> String {
    let t = toTraditional(text).lowercased()
    return String(String.UnicodeScalarView(t.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
  }

  /// Character error rate of `heard` against `reference`: edit distance of the normalised texts divided by the
  /// length of the normalised reference (0 = perfect; can pass 1 when much extra text was heard).
  public static func characterErrorRate(reference: String, heard: String) -> Double {
    let a = Array(normalize(reference).unicodeScalars), b = Array(normalize(heard).unicodeScalars)
    if a.isEmpty { return b.isEmpty ? 0 : 1 }
    if b.isEmpty { return 1 }
    var prev = Array(0...b.count)
    for i in 1...a.count {
      var cur = [i] + [Int](repeating: 0, count: b.count)
      for j in 1...b.count {
        cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
      }
      prev = cur
    }
    return Double(prev[b.count]) / Double(a.count)
  }

  /// "12%" style text for a rate.
  public static func percent(_ rate: Double) -> String { "\(Int((rate * 100).rounded()))%" }

  /// Latin words of the prompt (2+ letters) that the transcript missed, in prompt order, without repeats:
  /// the words worth offering for the Dictionary ("GitHub", "deck").
  public static func missedWords(reference: String, heard: String) -> [String] {
    let heardNorm = normalize(heard)
    var seen = Set<String>(), out: [String] = []
    var word = ""
    func flush() {
      defer { word = "" }
      guard word.count >= 2 else { return }
      let key = word.lowercased()
      if !heardNorm.contains(key), seen.insert(key).inserted { out.append(word) }
    }
    for ch in reference {
      if ch.isASCII && (ch.isLetter || ch.isNumber) { word.append(ch) } else { flush() }
    }
    flush()
    return out
  }
}
