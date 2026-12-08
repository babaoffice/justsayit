import Foundation
import Testing
@testable import JSICore

@Suite struct PreferredRoutingTests {
  // Kenny's case: Whisper puts Indonesian on top, but he only speaks Cantonese and English.
  @Test func indonesianIsNeverChosenWhenNotPreferred() {
    let probs: [String: Float] = ["id": 0.55, "en": 0.25, "yue": 0.1, "zh": 0.05, "ms": 0.05]
    let r = chooseLanguage(probs: probs, preferred: ["yue", "en"])
    #expect(["yue", "en"].contains(r))
    #expect(r == "en")
    // and with Cantonese the stronger of the two
    #expect(chooseLanguage(probs: ["id": 0.6, "en": 0.05, "yue": 0.2, "zh": 0.15], preferred: ["yue", "en"]) == "yue")
  }

  @Test func emptyPreferredIsAutoBehaviour() {
    let cases: [[String: Float]] = [
      ["id": 0.55, "en": 0.25, "yue": 0.1], ["zh": 0.2, "yue": 0.1, "en": 0.5, "fr": 0.2], ["en": 0.7, "yue": 0.3],
      ["fr": 0.5, "de": 0.5], [:], ["ja": 0.8, "zh": 0.1, "ko": 0.1],
    ]
    for p in cases { #expect(chooseLanguage(probs: p, preferred: []) == chooseLanguage(probs: p)) }
  }

  @Test func englishOnly() {
    #expect(chooseLanguage(probs: ["id": 0.9, "en": 0.05, "yue": 0.05], preferred: ["en"]) == "en")
    #expect(chooseLanguage(probs: ["yue": 0.9, "en": 0.1], preferred: ["en"]) == "en")
    #expect(chooseLanguage(probs: [:], preferred: ["en"]) == "en")
  }

  @Test func cantoneseOnly() {
    // Whisper says Mandarin: still Cantonese, because Cantonese is the only Chinese the user picked
    #expect(chooseLanguage(probs: ["zh": 0.7, "id": 0.2, "yue": 0.1], preferred: ["yue"]) == "yue")
    #expect(chooseLanguage(probs: ["id": 0.9, "en": 0.1], preferred: ["yue"]) == "yue")
  }

  @Test func mandarinOnlyAndBothChinese() {
    #expect(chooseLanguage(probs: ["yue": 0.8, "en": 0.2], preferred: ["zh"]) == "zh")
    #expect(chooseLanguage(probs: ["yue": 0.5, "zh": 0.2, "id": 0.3], preferred: ["zh", "yue"]) == "yue")
    #expect(chooseLanguage(probs: ["yue": 0.2, "zh": 0.5, "id": 0.3], preferred: ["zh", "yue"]) == "zh")
    #expect(chooseLanguage(probs: ["yue": 0.25, "zh": 0.25, "id": 0.5], preferred: ["zh", "yue"]) == "zh")  // tie -> zh
  }

  @Test func chineseGroupMassIsSummed() {
    // zh and yue alone are below en, together they beat it
    #expect(chooseLanguage(probs: ["en": 0.4, "zh": 0.3, "yue": 0.3], preferred: ["yue", "en"]) == "yue")
  }

  @Test func codeSwitchingKeepsChineseAboveThreshold() {
    // the same rule as Auto: 30 % Cantonese beside 70 % English still goes to SenseVoice
    #expect(chooseLanguage(probs: ["en": 0.7, "yue": 0.3], preferred: ["yue", "en"]) == "yue")
    #expect(chooseLanguage(probs: ["en": 0.8, "yue": 0.2], preferred: ["yue", "en"]) == "en")
  }

  @Test func onlyPreferredCodesCanWin() {
    #expect(chooseLanguage(probs: ["fr": 0.9, "de": 0.1], preferred: ["de", "ja"]) == "de")
    // nothing preferred has any mass: the first preferred language
    #expect(chooseLanguage(probs: ["fr": 1.0], preferred: ["ja", "ko"]) == "ja")
    #expect(chooseLanguage(probs: [:], preferred: ["ko", "ja"]) == "ko")
    #expect(chooseLanguage(probs: ["fr": 1.0], preferred: ["yue", "en"]) == "yue")
    #expect(chooseLanguage(probs: ["fr": 1.0], preferred: ["en", "yue"]) == "en")
  }

  @Test func tiesAreDeterministic() {
    for _ in 0..<20 {
      #expect(chooseLanguage(probs: ["fr": 0.5, "de": 0.5], preferred: ["fr", "de"]) == "de")
      #expect(chooseLanguage(probs: ["de": 0.5, "fr": 0.5], preferred: ["de", "fr"]) == "de")
    }
  }

  @Test func preferredIsCleaned() {
    #expect(chooseLanguage(probs: ["en": 0.6, "id": 0.4], preferred: ["", "EN", "en"]) == "en")
  }
}

@Suite struct LanguagePreferenceTests {
  @Test func listHasAllWhisperLanguagesPlusCantonese() {
    #expect(LanguagePreference.all.count == 100)
    #expect(Set(LanguagePreference.all.map(\.code)).count == 100)
    for code in ["en", "zh", "yue", "id", "ja", "ko", "fr", "de", "jw", "haw", "su", "nn"] {
      #expect(LanguagePreference.language(for: code) != nil, "\(code)")
    }
    for l in LanguagePreference.all { #expect(!l.english.isEmpty && !l.native.isEmpty, "\(l.code)") }
  }

  @Test func displayNames() {
    #expect(LanguagePreference.displayName("yue") == "Cantonese 廣東話")
    #expect(LanguagePreference.displayName("zh") == "Mandarin 普通話")
    #expect(LanguagePreference.displayName("en") == "English")
    #expect(LanguagePreference.displayName("xx") == "xx")
    #expect(LanguagePreference.language(for: "ja")?.chipTitle == "日本語")
    #expect(LanguagePreference.language(for: "ko")?.chipTitle == "한국어")
  }

  @Test func quickPicksExist() {
    #expect(LanguagePreference.quickPicks == ["yue", "zh", "en", "ja", "ko"])
    for c in LanguagePreference.quickPicks { #expect(LanguagePreference.language(for: c) != nil) }
  }

  @Test func suggestionFromMacLanguages() {
    #expect(LanguagePreference.suggestion(fromLocales: ["en-HK", "zh-Hant-HK"]) == ["yue", "en"])
    #expect(LanguagePreference.suggestion(fromLocales: ["zh-Hant-HK", "en-US"]) == ["yue", "en"])
    #expect(LanguagePreference.suggestion(fromLocales: ["zh-Hans-CN", "en-US"]) == ["zh", "en"])
    #expect(LanguagePreference.suggestion(fromLocales: ["zh-Hant-TW"]) == ["zh"])
    #expect(LanguagePreference.suggestion(fromLocales: ["yue-Hant-HK"]) == ["yue"])
    #expect(LanguagePreference.suggestion(fromLocales: ["en-US"]) == ["en"])
    #expect(LanguagePreference.suggestion(fromLocales: ["nb-NO", "ja-JP"]) == ["no", "ja"])
    #expect(LanguagePreference.suggestion(fromLocales: ["xx-YY"]).isEmpty)
    #expect(LanguagePreference.suggestion(fromLocales: []).isEmpty)
  }

  @Test func storedRoundTrip() throws {
    let d = try #require(UserDefaults(suiteName: "jsi-test-\(UUID().uuidString)"))
    #expect(LanguagePreference.stored(d).isEmpty)  // default is Auto
    LanguagePreference.save(["yue", "EN", "en", "klingon"], to: d)
    #expect(LanguagePreference.stored(d) == ["yue", "en"])
    #expect(d.stringArray(forKey: "preferredLanguages") == ["yue", "en"])
    LanguagePreference.save([], to: d)
    #expect(LanguagePreference.stored(d).isEmpty)
  }

  @Test func senseVoiceFallbackStaysInPreferredSet() {
    #expect(LanguagePreference.restrictSenseVoice(reported: "ja", preferred: []) == nil)
    #expect(LanguagePreference.restrictSenseVoice(reported: "ja", preferred: ["yue", "en"]) == "yue")
    #expect(LanguagePreference.restrictSenseVoice(reported: "en", preferred: ["yue", "en"]) == "en")
    #expect(LanguagePreference.restrictSenseVoice(reported: "zh", preferred: ["yue", "en"]) == "yue")
    #expect(LanguagePreference.restrictSenseVoice(reported: "yue", preferred: ["zh"]) == "zh")
    #expect(LanguagePreference.restrictSenseVoice(reported: "ko", preferred: ["fr", "en"]) == "en")
    #expect(LanguagePreference.restrictSenseVoice(reported: "ko", preferred: ["fr"]) == nil)
  }
}
