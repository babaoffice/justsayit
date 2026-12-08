import Testing
@testable import JSICore

@Suite struct HallucinationTests {
  @Test(arguments: [
    "Thank you.", "Thank you", "thank you!", "Thanks for watching!", "Thank you for watching.",
    "And I'll see you next time.", "And I’ll see you next time.", "Please subscribe", "Please subscribe to my channel.",
    "Bye.", "you", "謝謝", "謝謝大家。", "感谢观看", "請不吝點贊訂閱轉發打賞支持明鏡與點點欄目",
    "請不吝點贊 訂閱 轉發", "字幕由 Amara.org 社群提供", "ご視聴ありがとうございました", "Thank you. Thank you.",
  ])
  func knownPhraseOnShortSpeech(_ text: String) {
    #expect(isLikelyHallucination(text: text, speechSeconds: 0.4))
    #expect(isLikelyHallucination(text: text, speechSeconds: 1.49))
  }

  @Test(arguments: ["Thank you.", "Thanks for watching!", "And I'll see you next time.", "謝謝大家"])
  func knownPhraseOnLongerSpeechIsKept(_ text: String) {
    #expect(!isLikelyHallucination(text: text, speechSeconds: 1.5))
    #expect(!isLikelyHallucination(text: text, speechSeconds: 6))
  }

  @Test(arguments: [
    "Closed Captioning by www.blogspot.com", "Closed captioning by CaptionMax", "Captioning by Amara",
    "Subtitles by the Amara.org community", "subtitles by Alex", "Subtitled by the community",
    "字幕由Amara.org社群提供", "字幕由 志願者 提供", "字幕提供", "字幕 by 某某",
    "Closed Captioning by CaptionMax. Thanks for watching!",
  ])
  func creditPatternsAtAnyLength(_ text: String) {
    #expect(isLikelyHallucination(text: text, speechSeconds: 0.2))
    #expect(isLikelyHallucination(text: text, speechSeconds: 12))
  }

  @Test(arguments: [
    "Thank you for sending the report, I will review it tomorrow.",
    "Thanks, let's meet at three.",
    "我哋聽日開會",
    "幫我 send 個 file 俾 Peter",
    "Please subscribe me to the newsletter about gardening",
    "The subtitles are too small to read on this screen",
    "Thank you. See you at the office tomorrow.",
  ])
  func realSpeechIsKept(_ text: String) {
    #expect(!isLikelyHallucination(text: text, speechSeconds: 0.8))
    #expect(!isLikelyHallucination(text: text, speechSeconds: 5))
  }

  @Test func emptyIsNotAHallucination() {
    #expect(!isLikelyHallucination(text: "", speechSeconds: 0))
    #expect(!isLikelyHallucination(text: "  \n", speechSeconds: 0))
  }
}
