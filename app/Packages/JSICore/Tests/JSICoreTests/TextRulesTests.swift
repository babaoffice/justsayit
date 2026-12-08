import Testing
@testable import JSICore

// Ported from engine/tests/test_units.py (to_traditional, sanitize), plus the 係 / 系統 bug fix.

@Suite struct ToTraditionalTests {
  @Test(arguments: [
    ("客户", "客戶"), ("这个", "這個"), ("发送", "發送"),
    ("软件开发", "軟件開發"), ("今天天气很好", "今天天氣很好"), ("学习汉语", "學習漢語"),
    ("户口", "戶口"), ("这个问题", "這個問題"),
  ])
  func simplifiedToTraditional(simp: String, trad: String) {
    #expect(toTraditional(simp) == trad)
  }

  @Test(arguments: ["", "hello world", "ChatDaddy 123", "已經係繁體字"])
  func leavesOtherText(_ text: String) {
    #expect(toTraditional(text) == text)
  }

  @Test(arguments: [
    ("系咪", "係咪"), ("佢系唔系", "佢係唔係"), ("你就系咁", "你就係咁"), ("我都系", "我都係"),
    ("即系", "即係"), ("又系", "又係"), ("仲系", "仲係"),
    ("系啦", "係啦"), ("系囉", "係囉"), ("系喎", "係喎"), ("系嘅", "係嘅"), ("系咗", "係咗"),
    ("Chat 系咪 ok", "Chat 係咪 ok"),
  ])
  func haiContexts(src: String, expected: String) {
    #expect(toTraditional(src) == expected)
  }

  @Test(arguments: [
    ("系統", "系統"), ("系统", "系統"), ("操作系统", "操作系統"), ("这个系统很好", "這個系統很好"),
    ("我哋用嘅系统", "我哋用嘅系統"), ("体系", "體系"), ("关系", "關係"),
    ("他系我朋友", "他系我朋友"),  // not a listed context: left alone on purpose
  ])
  func systemStaysSystem(src: String, expected: String) {
    #expect(toTraditional(src) == expected)
  }

  /// Bug in the Python version: 都系統一 became 都係統一.
  @Test func systemAfterCantoneseParticle() {
    #expect(toTraditional("都系統一") == "都系統一")
    #expect(toTraditional("都系统一") == "都系統一")
    #expect(toTraditional("就系統") == "就系統")
    #expect(toTraditional("唔系統") == "唔系統")
    #expect(toTraditional("即系統") == "即系統")
    #expect(toTraditional("又系統") == "又系統")
    #expect(toTraditional("仲系統") == "仲系統")
  }

  @Test(arguments: ["系統", "系列", "系數", "系譜", "體系", "我哋都系列入名單", "就系數而言"])
  func wordsMadeWithXiAreUntouched(_ word: String) {
    #expect(fixHai(word) == word)
  }

  @Test func haiStillFixedBesideWords() {
    #expect(fixHai("系咪系統") == "係咪系統")
    #expect(fixHai("都系咁，系統一") == "都係咁，系統一")
  }
}

@Suite struct SanitizeTests {
  @Test func stripsControlAndBidiCharacters() {
    #expect(sanitize("hi\u{1B}[31mred\u{0}") == "hi[31mred")  // ESC and NUL gone
    #expect(sanitize("a\u{202E}b\u{2066}c\u{FEFF}d") == "abcd")  // bidi overrides + BOM gone
    #expect(sanitize("a\u{7F}b\u{85}c") == "abc")  // DEL and C1 controls
    #expect(sanitize("a\u{2028}b\u{2029}c") == "abc")
    #expect(sanitize("a\u{FFF9}b\u{FFFB}c") == "abc")
  }

  @Test func keepsNormalText() {
    #expect(sanitize("line1\nline2\ttab") == "line1\nline2\ttab")
    #expect(sanitize("我哋 係 Café 😀 한국어 ไทย 日本語") == "我哋 係 Café 😀 한국어 ไทย 日本語")
    #expect(sanitize("") == "")
  }

  @Test func normalisesLineEndings() {
    #expect(sanitize("a\r\nb\rc") == "a\nb\nc")
    #expect(sanitize("a\r\n\r\nb") == "a\n\nb")
    #expect(sanitize("a\r\u{1B}\nb") == "a\n\nb")  // an ESC between CR and LF is removed, the LF is kept
  }
}

@Test func replyWordingUsesHongKongForm() {
  #expect(toTraditional("佢哋想用 ChatDaddy 做 WhatsApp 自动回复") == "佢哋想用 ChatDaddy 做 WhatsApp 自動回覆")
  #expect(toTraditional("请尽快回复客人") == "請盡快回覆客人")
  #expect(toTraditional("系统已经回复正常") == "系統已經回復正常")
}
