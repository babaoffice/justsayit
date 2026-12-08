import Testing
@testable import JSICore

@Suite struct QuestionMarkTests {
  @Test func questionsGetAQuestionMark() {
    #expect(fixQuestionMark("點樣先可以令個細佛快啲。") == "點樣先可以令個細佛快啲？")
    #expect(fixQuestionMark("香港今日天氣點樣。") == "香港今日天氣點樣？")
    #expect(fixQuestionMark("你知道嗎。") == "你知道嗎？")
    #expect(fixQuestionMark("我哋開會。幾時有空。") == "我哋開會。幾時有空？")
  }

  @Test func statementsAndOtherEndingsAreKept() {
    #expect(fixQuestionMark("我唔知點樣做。") == "我唔知點樣做。")  // "how" inside a statement
    #expect(fixQuestionMark("呢個好貴。") == "呢個好貴。")
    #expect(fixQuestionMark("點樣先可以煮好一碗粥？") == "點樣先可以煮好一碗粥？")
    #expect(fixQuestionMark("Please send it.") == "Please send it.")
  }
}
