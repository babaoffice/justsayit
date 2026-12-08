import Foundation
import Testing
@testable import JSICore

@Suite struct QuitPolicyTests {
  @Test func userQuitPrompts() {
    #expect(QuitPolicy.shouldPrompt(reason: .user, updating: false))
  }

  @Test func updateRelaunchNeverPrompts() {
    #expect(!QuitPolicy.shouldPrompt(reason: .user, updating: true))
  }

  @Test func systemQuitNeverPrompts() {
    #expect(!QuitPolicy.shouldPrompt(reason: .system, updating: false))
    #expect(!QuitPolicy.shouldPrompt(reason: .system, updating: true))
  }

  @Test func reasonCodes() {
    #expect(QuitReason(appleEventReason: nil) == .user)
    #expect(QuitReason(appleEventReason: QuitReason.fourCC("quia")) == .user)   // kAEQuitAll
    #expect(QuitReason(appleEventReason: QuitReason.fourCC("????")) == .user)
    for code in ["logo", "rlgo", "rrst", "rsdn", "rest", "shut"] {
      #expect(QuitReason(appleEventReason: QuitReason.fourCC(code)) == .system, "\(code)")
    }
  }

  @Test func fourCharacterCodeMatchesTheSystem() {
    // 'quit' = 0x71756974
    #expect(QuitReason.fourCC("quit") == 0x7175_6974)
  }

  @Test func doublePress() {
    let t = Date(timeIntervalSince1970: 1000)
    #expect(QuitPolicy.isDoubleQuit(firstPress: t, now: t.addingTimeInterval(0.2)))
    #expect(QuitPolicy.isDoubleQuit(firstPress: t, now: t.addingTimeInterval(1.0)))
    #expect(!QuitPolicy.isDoubleQuit(firstPress: t, now: t.addingTimeInterval(2.5)))
    #expect(!QuitPolicy.isDoubleQuit(firstPress: t, now: t.addingTimeInterval(-1)))
  }
}
