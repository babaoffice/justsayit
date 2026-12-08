import Foundation

// MARK: - Simplified -> Traditional

/// Converts Simplified Chinese to Traditional with the built-in ICU transform `Hans-Hant`, then applies ``fixHai(_:)``.
/// Text with no Simplified characters (English, already-Traditional Chinese, empty) comes back unchanged.
public func toTraditional(_ text: String) -> String {
  let converted = text.applyingTransform(StringTransform("Hans-Hant"), reverse: false) ?? text
  return fixReply(fixHai(converted))
}

/// ICU turns 回复 into 回復 (recover). For "reply", Hong Kong and Taiwan write 回覆, so fix the clear reply phrases.
/// 回復正常 / 回復健康 (recover) stay as they are.
public func fixReply(_ text: String) -> String {
  var t = text
  for (a, b) in [("自動回復", "自動回覆"), ("快速回復", "快速回覆"), ("盡快回復", "盡快回覆"), ("回復訊息", "回覆訊息"),
                 ("回復信息", "回覆信息"), ("回復郵件", "回覆郵件"), ("回復客", "回覆客"), ("回復你", "回覆你"),
                 ("回復佢", "回覆佢"), ("回復我", "回覆我"), ("回復他", "回覆他"), ("回復她", "回覆她"), ("回復email", "回覆email"),
                 ("回復 email", "回覆 email")] {
    t = t.replacingOccurrences(of: a, with: b)
  }
  return t
}

/// SenseVoice often writes the Cantonese 係 as 系. Rewrites 系 to 係 where that is unambiguous:
/// before one of 咪唔啦囉喎嘅咗, or after one of 唔就都即又仲.
///
/// It leaves 系 alone when the next character makes a word with it (系統, 系列, 系數, 系譜),
/// so 「都系統一」 stays 「都系統一」. (The Python version rewrote that to 都係統一.)
public func fixHai(_ text: String) -> String {
  let scalars = Array(text.unicodeScalars)
  guard scalars.contains("系") else { return text }
  let before: Set<Unicode.Scalar> = ["咪", "唔", "啦", "囉", "喎", "嘅", "咗"]
  let after: Set<Unicode.Scalar> = ["唔", "就", "都", "即", "又", "仲"]
  // Second character of the common words that start with 系.
  let wordSecond: Set<Unicode.Scalar> = ["統", "统", "列", "數", "数", "譜", "谱"]
  var out = String.UnicodeScalarView()
  for (i, s) in scalars.enumerated() {
    guard s == "系" else { out.append(s); continue }
    let next = i + 1 < scalars.count ? scalars[i + 1] : nil
    let prev = i > 0 ? scalars[i - 1] : nil
    if let next, wordSecond.contains(next) { out.append(s); continue }
    if (next.map(before.contains) ?? false) || (prev.map(after.contains) ?? false) {
      out.append("係")
    } else {
      out.append(s)
    }
  }
  return String(out)
}

// MARK: - Output safety

/// True for characters that must never reach the focused app: control characters (ESC, NUL, DEL, C1),
/// line/paragraph separators, bidi overrides and isolates, BOM, interlinear annotation marks.
/// `\n` and `\t` are kept.
private func isUnsafe(_ s: Unicode.Scalar) -> Bool {
  switch s.value {
  case 0x00...0x08, 0x0B, 0x0C, 0x0E...0x1F, 0x7F...0x9F,
       0x2028, 0x2029, 0x202A...0x202E, 0x2066...0x2069, 0xFEFF, 0xFFF9...0xFFFB:
    return true
  default:
    return false
  }
}

/// Makes text safe to paste into any app: normalises `\r\n` and `\r` to `\n`, then removes control
/// characters and bidi overrides. Keeps `\n` and `\t`.
public func sanitize(_ text: String) -> String {
  // Work on scalars: Swift treats "\r\n" as one Character, so normalise by scalar.
  var out = String.UnicodeScalarView()
  var previousWasCR = false
  for s in text.unicodeScalars {
    if s == "\r" {
      out.append("\n")
      previousWasCR = true
      continue
    }
    defer { previousWasCR = false }
    if s == "\n" && previousWasCR { continue }
    if isUnsafe(s) { continue }
    out.append(s)
  }
  return String(out)
}

// MARK: - Hallucination filter

/// Whisper turns silence or noise into stock phrases ("Thank you.", "Thanks for watching!", ...).
/// Returns true when `text` should be dropped:
/// - any text that credits captions or subtitles ("Closed captioning by ...", "Subtitles by ...", "字幕由...提供"), at any length of speech;
/// - a known stock phrase (alone, or repeated) when the speech was shorter than 1.5 seconds.
///
/// - Parameters:
///   - text: the transcript.
///   - speechSeconds: seconds of real speech the VAD found.
public func isLikelyHallucination(text: String, speechSeconds: Double) -> Bool {
  let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
  if trimmed.isEmpty { return false }
  if HallucinationData.creditPatterns.contains(where: { $0.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) != nil }) {
    return true
  }
  guard speechSeconds < HallucinationData.shortSpeechSeconds else { return false }
  // Every sentence must be a known phrase ("Thank you. Thank you." counts).
  let parts = HallucinationData.splitSentences(trimmed)
  return !parts.isEmpty && parts.allSatisfy { HallucinationData.knownPhrases.contains($0) }
}

enum HallucinationData {
  /// Speech shorter than this makes a stock phrase suspicious.
  static let shortSpeechSeconds = 1.5

  /// Lowercased phrases with punctuation removed and spaces collapsed.
  static let knownPhrases: Set<String> = Set([
    // English
    "thank you", "thanks", "thank you very much", "thank you so much", "thanks for watching",
    "thank you for watching", "thanks for watching this video", "thank you for watching this video",
    "thanks for listening", "thank you for listening", "thank you for your attention",
    "and ill see you next time", "ill see you next time", "see you next time", "see you in the next video",
    "see you in the next one", "see you later", "bye", "bye bye", "goodbye",
    "please subscribe", "please subscribe to my channel", "please like and subscribe",
    "like and subscribe", "dont forget to subscribe", "subscribe to my channel", "subscribe",
    "you", "the end",
    // Chinese (Simplified + Traditional)
    "謝謝", "谢谢", "謝謝大家", "谢谢大家", "謝謝觀看", "谢谢观看", "謝謝收看", "谢谢收看", "感謝觀看", "感谢观看",
    "感謝收看", "感谢收看", "謝謝你的觀看", "谢谢你的观看", "謝謝您的觀看", "谢谢您的观看",
    "謝謝大家收看", "谢谢大家收看", "謝謝大家觀看", "谢谢大家观看",
    "請訂閱", "请订阅", "請訂閱我的頻道", "请订阅我的频道", "請不吝點贊訂閱轉發打賞支持明鏡與點點欄目",
    "请不吝点赞订阅转发打赏支持明镜与点点栏目", "請不吝點贊訂閱", "请不吝点赞订阅", "請不吝點贊", "请不吝点赞",
    "下集再見", "下期再見", "下期见", "下期見", "下次再見", "下次再见", "我們下次見", "我们下次见", "再見", "再见", "拜拜",
    "謝謝觀賞", "谢谢观赏", "喜歡請訂閱", "喜欢请订阅", "點讚訂閱", "点赞订阅",
    // Japanese
    "ご視聴ありがとうございました", "ご視聴ありがとうございます", "ありがとうございました", "ありがとうございます",
    "チャンネル登録お願いします", "チャンネル登録をお願いします", "チャンネル登録よろしくお願いします",
    "最後までご視聴いただきありがとうございました", "おやすみなさい",
    // Korean
    "시청해 주셔서 감사합니다", "시청해주셔서 감사합니다", "구독과 좋아요 부탁드립니다", "감사합니다",
    // Other common ones
    "gracias", "gracias por ver el video", "merci", "merci davoir regardé cette vidéo", "danke", "danke fürs zuschauen",
    "vielen dank", "untertitel der amara.org-community",
  ].map(squash))

  /// "captioning by", "subtitles by" and friends; matches anywhere in the text.
  static let creditPatterns: [NSRegularExpression] = [
    #"(closed[\s-]*)?captioning\s+(provided\s+)?by"#,
    #"(closed[\s-]*)?captions?\s+(provided\s+)?by"#,
    #"sub[\s-]*titles?\s+(provided\s+|made\s+)?(by|from)"#,
    #"sub[\s-]*titled\s+by"#,
    #"amara\.org"#,
    #"字幕\s*(由.{0,30}(提供|製作|制作|翻[译譯])|提供|志[愿願]者|by)"#,
    #"由.{1,30}提供字幕"#,
    #"[请請]不[吝啬吝嗇]*[点點][赞贊]"#,
    #"자막\s*(제공|by)"#,
  ].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

  /// Lowercases, folds curly apostrophes, drops punctuation and symbols, collapses spaces.
  static func normalize(_ s: String) -> String {
    var out = ""
    var lastSpace = true
    for ch in s.lowercased().unicodeScalars {
      if CharacterSet.punctuationCharacters.contains(ch) || CharacterSet.symbols.contains(ch) {
        // Apostrophes join ("I'll" -> "ill"); other punctuation separates words.
        if ch == "'" || ch == "\u{2019}" || ch == "\u{2018}" { continue }
        if !lastSpace { out.append(" "); lastSpace = true }
      } else if CharacterSet.whitespacesAndNewlines.contains(ch) {
        if !lastSpace { out.append(" "); lastSpace = true }
      } else {
        out.unicodeScalars.append(ch)
        lastSpace = false
      }
    }
    return out.trimmingCharacters(in: .whitespaces)
  }

  /// ``normalize(_:)`` with the spaces removed, so Chinese phrases match however the transcript spaced them.
  static func squash(_ s: String) -> String {
    normalize(s).replacingOccurrences(of: " ", with: "")
  }

  /// Splits on sentence punctuation (ASCII and CJK), normalises each part, drops empty parts.
  static func splitSentences(_ s: String) -> [String] {
    var parts: [String] = []
    var current = ""
    for ch in s {
      if ".!?。！？\n…".contains(ch) {
        parts.append(current)
        current = ""
      } else {
        current.append(ch)
      }
    }
    parts.append(current)
    return parts.map(squash).filter { !$0.isEmpty }
  }
}

private extension NSRegularExpression {
  func firstMatch(in s: String, range: NSRange) -> NSTextCheckingResult? {
    firstMatch(in: s, options: [], range: range)
  }
}

// MARK: - Question mark

/// The cleanup model often leaves 。 after a Chinese question when the recogniser already wrote one. If the last
/// sentence is clearly a question, the final 。 becomes ？. Conservative: the sentence has to start with a question
/// word (點樣, 幾時, 如何, 可唔可以 ...) or end with a question particle or word (嗎, 呢, 咩, 點樣 ...), so
/// 「我唔知點樣做。」 and 「呢個好貴。」 stay as they are.
public func fixQuestionMark(_ text: String) -> String {
  guard text.hasSuffix("。") else { return text }
  let body = String(text.dropLast())
  let last = body.split(omittingEmptySubsequences: false, whereSeparator: { "。！？!?\n".contains($0) }).last.map(String.init) ?? body
  let sentence = last.trimmingCharacters(in: .whitespaces)
  let starts = ["點樣", "點解", "幾時", "邊個", "邊度", "邊啲", "幾多", "如何", "為什麼", "為甚麼", "什麼時候", "怎麼", "怎樣",
                "係咪", "是否", "有冇", "可唔可以", "可不可以", "得唔得", "好唔好", "你係咪", "你有冇", "你可唔可以"]
  let ends = ["嗎", "呢", "咩", "點樣", "如何", "幾多", "邊度", "邊個", "幾時", "吖", "麼"]
  if starts.contains(where: { sentence.hasPrefix($0) }) || ends.contains(where: { sentence.hasSuffix($0) }) {
    return body + "？"
  }
  return text
}
