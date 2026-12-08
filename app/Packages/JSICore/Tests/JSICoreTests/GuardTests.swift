import Testing
@testable import JSICore

// Ported from engine/tests/test_units.py (looks_safe, choose_engine), plus the Japanese bug fix.

@Suite struct LooksSafeTests {
  @Test func rejectsEmpty() {
    #expect(!looksSafe(raw: "hello world", cleaned: "", lang: "en"))
    #expect(!looksSafe(raw: "你好嗎", cleaned: "", lang: "yue"))
  }

  @Test(arguments: [
    ("0123456789", "01234", true),  // exactly 0.5 is allowed
    ("0123456789", "0123", false),  // 0.4: summarised away
    ("0123456789", "0123456789012345", true),  // exactly 1.6 is allowed
    ("0123456789", "01234567890123456", false),  // 1.7: answered / expanded
  ])
  func lengthRatioLatin(raw: String, cleaned: String, ok: Bool) {
    #expect(looksSafe(raw: raw, cleaned: cleaned, lang: "en") == ok)
  }

  @Test func lengthRatioChinese() {
    let raw = "我想問下聽日三點得唔得"  // 11 characters
    #expect(looksSafe(raw: raw, cleaned: "我想問下，聽日三點得唔得？", lang: "yue"))
    #expect(!looksSafe(raw: raw, cleaned: "好", lang: "yue"))
    #expect(!looksSafe(raw: raw, cleaned: String(repeating: "我想問下聽日三點得唔得", count: 3), lang: "yue"))
  }

  @Test func emptyRawDoesNotCrash() {
    #expect(!looksSafe(raw: "", cleaned: "hello there friend", lang: "en"))
  }

  @Test func chineseStaysChinese() {
    let raw = "我想用 chat daddy 發 message"
    #expect(looksSafe(raw: raw, cleaned: "我想用 ChatDaddy 發 message。", lang: "yue"))
    #expect(looksSafe(raw: raw, cleaned: "我想用 ChatDaddy 發 message。", lang: "zh"))
    // translated to English: no Chinese character left
    #expect(!looksSafe(raw: "我想用聊天工具發訊息俾客", cleaned: "I want to use a chat tool to message customers", lang: "zh"))
  }

  @Test func chineseMixedWithEnglishOk() {
    #expect(looksSafe(raw: "幫我 send 個 file 俾 Peter", cleaned: "幫我 send 個 file 俾 Peter。", lang: "yue"))
  }

  @Test(arguments: [
    ("내일 회의에서 만나요", "內일 회의에서 만나요"),  // one hangul turned into a Chinese character
    ("내일 회의에서 만나요", "明天會議上見面"),  // whole sentence translated to Chinese
  ])
  func koreanRejectsChinese(raw: String, cleaned: String) {
    #expect(!looksSafe(raw: raw, cleaned: cleaned, lang: "ko"))
  }

  @Test func koreanOk() {
    #expect(looksSafe(raw: "내일 회의에서 만나요", cleaned: "내일 회의에서 만나요.", lang: "ko"))
  }

  @Test(arguments: [
    ("en", "see you tomorrow at the meeting", "see you 明天 at the meeting"),
    ("fr", "rendez vous demain soir ok", "rendez vous 明天 soir ok"),
    ("en", "we meet at noon tomorrow okay", "我們明天中午見面好嗎"),
    ("de", "wir treffen uns morgen früh", "wir treffen uns 早上"),
  ])
  func latinRejectsGainedChinese(lang: String, raw: String, cleaned: String) {
    #expect(!looksSafe(raw: raw, cleaned: cleaned, lang: lang))
  }

  @Test func latinKeepsExistingChinese() {
    let raw = "we use 微信 to chat with the team"
    #expect(looksSafe(raw: raw, cleaned: "We use 微信 to chat with the team.", lang: "en"))
    #expect(!looksSafe(raw: raw, cleaned: "We use 微信 to 聊天 with the team.", lang: "en"))
  }

  @Test func latinOk() {
    #expect(looksSafe(raw: "um so i think we should meet on monday", cleaned: "So I think we should meet on Monday.", lang: "en"))
    #expect(looksSafe(raw: "bonjour je voudrais une table", cleaned: "Bonjour, je voudrais une table.", lang: "fr"))
  }

  @Test func scriptChangeRejected() {
    // raw Latin, cleaned Hangul: different main script -> translated
    #expect(!looksSafe(raw: "see you tomorrow at the office", cleaned: "내일 사무실에서 봐요 정말", lang: "en"))
  }

  @Test func japaneseKanjiAllowed() {
    #expect(looksSafe(raw: "明日の会議は午後3時から", cleaned: "明日の会議は午後3時からです。", lang: "ja"))
  }

  /// Bug in the Python version: hiragana -> kanji flipped the main script from kana to han and the cleanup was dropped.
  @Test func japaneseHiraganaToKanji() {
    #expect(looksSafe(raw: "明日のかいぎは午後3時から", cleaned: "明日の会議は午後3時から。", lang: "ja"))
    #expect(looksSafe(raw: "きょうのかいぎはごごさんじからです", cleaned: "今日の会議は午後三時からです。", lang: "ja"))
  }

  @Test func japaneseStillRejectsTranslation() {
    #expect(!looksSafe(raw: "明日の会議は午後3時から", cleaned: "Tomorrow's meeting starts at 3 pm.", lang: "ja"))
    #expect(!looksSafe(raw: "明日の会議は午後3時から", cleaned: "내일 회의는 오후 3시부터", lang: "ja"))
  }

  @Test func kanjiNotAllowedForOthers() {
    // the same text under a non-Japanese code must be rejected when it gains Han characters
    #expect(!looksSafe(raw: "あしたの会議はごごさんじ", cleaned: "明日の会議は午後三時です", lang: "ko"))
  }
}

@Suite struct RoutingTests {
  @Test func chineseShareThreshold() {
    #expect(chooseLanguage(probs: ["zh": 0.2, "yue": 0.1, "en": 0.5, "fr": 0.2]) == "zh")  // 0.30 >= 0.25
    #expect(chooseLanguage(probs: ["zh": 0.1, "yue": 0.2, "en": 0.5, "fr": 0.2]) == "yue")
    #expect(chooseLanguage(probs: ["zh": 0.1, "yue": 0.1, "en": 0.6, "fr": 0.2]) == "en")  // 0.20 < 0.25
  }

  @Test func boundaryIsInclusive() {
    #expect(chooseLanguage(probs: ["zh": 0.125, "yue": 0.125, "en": 0.75]) == "zh")  // exactly 0.25, tie -> zh
    #expect(chooseLanguage(probs: ["zh": 0.25, "en": 0.75]) == "zh")
    #expect(chooseLanguage(probs: ["yue": 0.25, "en": 0.75]) == "yue")
    #expect(chooseLanguage(probs: ["yue": 0.2499, "en": 0.7501]) == "en")
  }

  @Test func pureChineseAndOthers() {
    #expect(chooseLanguage(probs: ["zh": 0.9, "en": 0.1]) == "zh")
    #expect(chooseLanguage(probs: ["yue": 0.95, "zh": 0.04]) == "yue")
    #expect(chooseLanguage(probs: ["ja": 0.8, "zh": 0.1, "ko": 0.1]) == "ja")
    #expect(chooseLanguage(probs: ["ko": 0.99]) == "ko")
  }

  @Test func chineseWinsOverLargerOtherLanguage() {
    // code-switching: English is top but 30 % Cantonese -> SenseVoice handles the mix
    #expect(chooseLanguage(probs: ["en": 0.7, "yue": 0.3]) == "yue")
  }

  @Test func missingKeysAndEmpty() {
    #expect(chooseLanguage(probs: ["fr": 1.0]) == "fr")
    #expect(chooseLanguage(probs: [:]) == "en")
  }

  @Test func tieBetweenOthersIsDeterministic() {
    for _ in 0..<20 { #expect(chooseLanguage(probs: ["fr": 0.5, "de": 0.5]) == "de") }
  }

  @Test func usesSenseVoiceOnlyForChinese() {
    #expect(usesSenseVoice("zh"))
    #expect(usesSenseVoice("yue"))
    for l in ["en", "ja", "ko", "fr", "de", "th", "", "zh-TW"] { #expect(!usesSenseVoice(l)) }
  }
}
