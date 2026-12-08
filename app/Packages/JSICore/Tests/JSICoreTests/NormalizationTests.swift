import Testing
@testable import JSICore

@Suite struct CantoneseOrthographyTests {
  @Test(arguments: [
    ("但系真系唔得", "但係真係唔得"),
    ("系啊，呢個相你幫手諗一諗", "係啊，呢個相你幫手諗一諗"),
    ("得噶啦，我哋走", "得㗎啦，我哋走"),
    ("呢個系統好嘅", "呢個系統好嘅"),          // 系統 stays
    ("呢個產品系列唔錯", "呢個產品系列唔錯"),      // 系列 stays
    ("佢係體系入面嘅人", "佢係體系入面嘅人"),      // 體系 stays
  ])
  func cantonese(src: String, expected: String) {
    #expect(fixCantoneseOrthography(src) == expected)
  }

  @Test(arguments: ["這個系統是新的", "他是我的學長，系所很大", "this 系 is English", ""])
  func mandarinAndEnglishUnchanged(text: String) {
    #expect(fixCantoneseOrthography(text) == text)
  }

  @Test func detectsCantonese() {
    #expect(looksCantonese("我唔知"))
    #expect(!looksCantonese("我不知道"))
    #expect(!looksCantonese("hello"))
  }
}

@Suite struct SpokenLettersTests {
  @Test(arguments: [
    ("你需唔需要重新寫嗰個 a d r 決策表", "你需唔需要重新寫嗰個 ADR 決策表"),
    ("同 c t o 傾完", "同 CTO 傾完"),
    ("我要去整一個好啲嘅 v 四嘅", "我要去整一個好啲嘅 V4嘅"),
    ("因為 v 一點八就係", "因為 V1.8就係"),
    ("個 u i 好靚", "個 UI 好靚"),
    ("v4", "V4"),
  ])
  func letters(src: String, expected: String) {
    #expect(normalizeSpokenLetters(src) == expected)
  }

  @Test(arguments: ["I have a plan", "this is a b test words", "Version v is mine", "hello world"])
  func realEnglishUnchanged(text: String) {
    // "a b" between English words with 2 letters only is not an acronym
    #expect(normalizeSpokenLetters(text) == text)
  }
}

@Suite struct InverseTextNormalizationTests {
  @Test(arguments: [
    ("四十", "40"),
    ("十二月七號", "12 月 7 號"),
    ("十二月七日至十日從香港出發", "12 月 7 日至 10 日從香港出發"),
    ("現在開車過來可能還要二十分鐘", "現在開車過來可能還要 20 分鐘"),
    ("呢度搵十個專家", "呢度搵 10 個專家"),
    ("開咗二十 agents", "開咗 20 agents"),
    ("點解係多達四十隻呢", "點解係多達 40 隻呢"),
    ("百分之十", "10%"),
    ("增長百分之一百", "增長 100%"),
    ("二零二六年", "2026 年"),
    ("一百二十五個", "125 個"),
    ("二千零二十", "2020"),
    ("二十萬蚊", "20 萬蚊"),
    ("三點鐘開會", "3 點鐘開會"),
    ("一百二", "120"),
  ])
  func converts(src: String, expected: String) {
    #expect(inverseTextNormalize(src) == expected)
  }

  @Test(arguments: [
    "我見你開咗兩個十 agent", "一個人", "三次", "第二", "第二十個", "十分好", "十足", "一些嘢", "我哋一起去", "唯一嘅", "三五成群", "hello 12 world", "", "二",
  ])
  func leavesWordsAlone(text: String) {
    #expect(inverseTextNormalize(text) == text)
  }

  @Test func chineseNumberValues() {
    #expect(chineseNumberValue(Array("十")) == 10)
    #expect(chineseNumberValue(Array("十二")) == 12)
    #expect(chineseNumberValue(Array("二十")) == 20)
    #expect(chineseNumberValue(Array("一百零五")) == 105)
    #expect(chineseNumberValue(Array("兩百")) == 200)
    #expect(chineseNumberValue(Array("二零二六")) == nil)   // positional digits, not a count
    #expect(chineseNumberValue(Array("百")) == nil)
  }
}

@Suite struct LayoutTests {
  @Test func stripsMarkersAndBreaks() {
    #expect(withoutLayout("買嘢：\n1. 香蕉\n2. 燕麥奶\n3. 黑朱古力\n慢慢買。") == "買嘢： 香蕉 燕麥奶 黑朱古力 慢慢買。")
    #expect(withoutLayout("- a\n(b) c") == "a c")
    #expect(withoutLayout("一行") == "一行")
    #expect(withoutLayout("第一段。\n\n第二段。") == "第一段。 第二段。")
  }
  @Test func guardIgnoresLayout() {
    let raw = "第一 買香蕉 第二 買燕麥奶 第三 買黑朱古力"
    #expect(looksSafe(raw: raw, cleaned: "1. 買香蕉\n2. 買燕麥奶\n3. 買黑朱古力", lang: "yue"))
    #expect(writtenKeepsContent(source: "我哋用緊 API 做嘢 另外做嘢", written: "我們正在使用 API 做事。\n\n另外做事。"))
  }
}

@Suite struct RerouteTests {
  @Test func latinShareCounts() {
    #expect(latinShare("") == 0)
    #expect(latinShare("hello") == 1)
    #expect(latinShare("你好") == 0)
    #expect(abs(latinShare("ab你好") - 0.5) < 0.001)
  }

  @Test func triesEnglishOnlyWhenAllowedAndUnsure() {
    // English allowed, text mostly Latin -> try
    #expect(shouldTryEnglish(chineseText: "I set the requirements of how", chineseProb: 0.9, englishAllowed: true))
    // English allowed, Chinese group weak -> try
    #expect(shouldTryEnglish(chineseText: "長如星拉", chineseProb: 0.3, englishAllowed: true))
    // clear Cantonese -> no
    #expect(!shouldTryEnglish(chineseText: "我哋去 plan 一下", chineseProb: 0.95, englishAllowed: true))
    // English not among the speaker's languages -> no
    #expect(!shouldTryEnglish(chineseText: "I set the requirements", chineseProb: 0.1, englishAllowed: false))
    // English heard a little (0.07) although Chinese is 0.92 -> try; Cantonese with English words (0.02) -> no
    #expect(shouldTryEnglish(chineseText: "s i 系 recur啊", chineseProb: 0.92, englishProb: 0.07, englishAllowed: true))
    #expect(!shouldTryEnglish(chineseText: "我哋去 plan 一下", chineseProb: 0.97, englishProb: 0.02, englishAllowed: true))
  }

  @Test func prefersConfidentLatinEnglish() {
    #expect(preferEnglish(englishText: "All I want to ask is this.", englishLogProb: -0.3, englishProb: 0.5))
    #expect(!preferEnglish(englishText: "All I want to ask is this.", englishLogProb: -0.9, englishProb: 0.5))   // shaky
    #expect(!preferEnglish(englishText: "All I want to ask is this.", englishLogProb: -0.3, englishProb: 0.05))  // Whisper does not hear English
    #expect(!preferEnglish(englishText: "I want 你好 world", englishLogProb: -0.3, englishProb: 0.5))            // not Latin
    #expect(!preferEnglish(englishText: "", englishLogProb: 0, englishProb: 1))
  }
}

@Suite struct WrittenGuardTests {
  @Test func acceptsWordingChange() {
    #expect(writtenKeepsContent(source: "我哋用緊 ChatDaddy 嘅 API", written: "我們正在使用 ChatDaddy 的 API"))
  }
  @Test func rejectsDroppedEnglishTerm() {
    #expect(!writtenKeepsContent(source: "我哋用緊 ChatDaddy 嘅 API 做 deploy", written: "我們正在使用 ChatDaddy 的 API 做部署"))
  }
  @Test func rejectsAddedEnglishWord() {
    #expect(!writtenKeepsContent(source: "我哋用緊 API 做嘢", written: "我們正在使用 API 做 Workflow"))
  }
  @Test func allowsVocabularyFix() {
    #expect(writtenKeepsContent(source: "我哋用緊 codeex 嚟寫 code", written: "我們正在使用 Codex 來寫 code", vocab: ["Codex"]))
    #expect(!writtenKeepsContent(source: "我哋用緊 codeex 嚟寫 code", written: "我們正在使用 Codex 來寫 code"))
  }
  @Test func allowsDroppingFillers() {
    #expect(writtenKeepsContent(source: "um 我哋 ok 用緊 API 做嘢", written: "我們正在使用 API 做事情"))
  }
  @Test func rejectsTooShortOrTooLong() {
    #expect(!writtenKeepsContent(source: "我哋今日喺公司開咗個好長嘅會議討論新產品嘅計劃", written: "我們開會。"))
    #expect(!writtenKeepsContent(source: "我哋開會", written: "我們今天在公司開了一個很長的會議討論新產品的計劃與安排"))
  }
  @Test func numbersAreNormalisedBeforeComparing() {
    #expect(writtenKeepsContent(source: "要二十分鐘", written: "需要 20 分鐘"))
    #expect(!writtenKeepsContent(source: "要 20 分鐘", written: "需要三十分鐘"))
  }
}
