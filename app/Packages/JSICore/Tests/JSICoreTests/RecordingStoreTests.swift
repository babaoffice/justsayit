import AVFoundation
import Foundation
import Testing
@testable import JSICore

private func tempStore() -> (RecordingStore, URL) {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("jsi-rec-\(UUID().uuidString)", isDirectory: true)
  return (RecordingStore(directory: root.appendingPathComponent("recordings", isDirectory: true)), root)
}

private func tone(seconds: Double, hz: Double = 440, amp: Float = 0.4) -> [Float] {
  (0..<Int(seconds * 16000)).map { amp * Float(sin(2 * Double.pi * hz * Double($0) / 16000)) }
}

private func mode(_ url: URL) -> Int {
  Int((try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int ?? -1)
}

@Suite struct RecordingStoreTests {
  @Test func savesPrivateCompressedAndReadsBack() throws {
    let (store, root) = tempStore()
    defer { try? FileManager.default.removeItem(at: root) }
    let id = UUID()
    let audio = tone(seconds: 3)
    try store.save(samples: audio, id: id)
    let url = store.url(for: id)
    #expect(url.lastPathComponent == "\(id.uuidString).m4a")
    #expect(store.exists(id))
    #expect(mode(url) == 0o600)
    #expect(mode(store.directory) == 0o700)
    // AAC about 32 kbps: 3 s is about 12 KB, far below the 96 KB of 16-bit PCM
    let bytes = store.totalBytes()
    #expect(bytes > 2_000 && bytes < 30_000, "\(bytes)")
    #expect((try url.resourceValues(forKeys: [.isExcludedFromBackupKey])).isExcludedFromBackup == true)
    #expect((try store.directory.resourceValues(forKeys: [.isExcludedFromBackupKey])).isExcludedFromBackup == true)
    // no temporary file is left behind
    #expect(try FileManager.default.contentsOfDirectory(atPath: store.directory.path).allSatisfy { !$0.hasPrefix(".") })

    let back = try RecordingStore.samples(from: url)
    #expect(abs(back.count - audio.count) < 3000)
    func rms(_ x: [Float]) -> Float { (x.reduce(0) { $0 + $1 * $1 } / Float(x.count)).squareRoot() }
    #expect(abs(rms(back) - rms(audio)) < 0.1 * rms(audio))
  }

  @Test func emptyAudioIsRefused() {
    let (store, root) = tempStore()
    defer { try? FileManager.default.removeItem(at: root) }
    #expect(throws: RecordingError.noAudio) { try store.save(samples: [], id: UUID()) }
    #expect(store.ids().isEmpty)
  }

  @Test func deleteOneAndAll() throws {
    let (store, root) = tempStore()
    defer { try? FileManager.default.removeItem(at: root) }
    let a = UUID(), b = UUID(), c = UUID()
    for id in [a, b, c] { try store.save(samples: tone(seconds: 1), id: id) }
    #expect(store.ids() == [a, b, c])
    store.delete(b)
    #expect(store.ids() == [a, c])
    store.delete(b)   // already gone: no error
    try store.saveVoiceCheck(samples: tone(seconds: 1), name: "step-1")
    #expect(store.deleteAll() == 2)
    #expect(store.ids().isEmpty)
    // the voice-check clip is not a history recording: Clear history leaves it
    #expect(FileManager.default.fileExists(atPath: store.voiceCheckDirectory.appendingPathComponent("step-1.m4a").path))
    #expect(store.deleteVoiceCheck() == 1)
  }

  @Test func sweepKeepsOnlyWhatHistoryOwns() throws {
    let (store, root) = tempStore()
    defer { try? FileManager.default.removeItem(at: root) }
    let keep = UUID(), drop = UUID()
    try store.save(samples: tone(seconds: 1), id: keep)
    try store.save(samples: tone(seconds: 1), id: drop)
    // a stale temporary file and an unrelated file
    FileManager.default.createFile(atPath: store.directory.appendingPathComponent(".tmp-123.m4a").path, contents: Data([1]))
    FileManager.default.createFile(atPath: store.directory.appendingPathComponent("notes.txt").path, contents: Data([1]))
    #expect(store.sweep(keeping: [keep]) == 1)
    #expect(store.ids() == [keep])
    let left = try FileManager.default.contentsOfDirectory(atPath: store.directory.path).sorted()
    #expect(left == ["\(keep.uuidString).m4a", "notes.txt"].sorted())
  }

  @Test func pruneDeletesOldClipsOnly() throws {
    let (store, root) = tempStore()
    defer { try? FileManager.default.removeItem(at: root) }
    let old = UUID(), fresh = UUID()
    try store.save(samples: tone(seconds: 1), id: old)
    try store.save(samples: tone(seconds: 1), id: fresh)
    let eightDaysAgo = Date().addingTimeInterval(-8 * 86400)
    try FileManager.default.setAttributes([.modificationDate: eightDaysAgo], ofItemAtPath: store.url(for: old).path)
    #expect(store.prune(olderThan: Date().addingTimeInterval(-7 * 86400)) == 1)
    #expect(store.ids() == [fresh])
  }

  @Test func voiceCheckClipsHaveSafeNames() throws {
    let (store, root) = tempStore()
    defer { try? FileManager.default.removeItem(at: root) }
    let u = try store.saveVoiceCheck(samples: tone(seconds: 1), name: "../../evil/1")
    #expect(u.deletingLastPathComponent() == store.voiceCheckDirectory)
    #expect(u.lastPathComponent == "evil1.m4a")
    #expect(mode(u) == 0o600)
  }

  @Test func readsWavFilesAtOtherRates() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("jsi-wav-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("t.wav")
    let fmt = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 44100, channels: 2, interleaved: true))
    do {  // the file is closed when the writer goes out of scope
      let file = try AVAudioFile(forWriting: url, settings: fmt.settings, commonFormat: .pcmFormatInt16, interleaved: true)
      let buf = try #require(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 44100))
      buf.frameLength = 44100
      let p = try #require(buf.int16ChannelData?[0])
      for i in 0..<44100 { let v = Int16(8000 * sin(2 * Double.pi * 300 * Double(i) / 44100)); p[2 * i] = v; p[2 * i + 1] = v }
      try file.write(from: buf)
    }
    let s = try RecordingStore.samples(from: url)
    #expect(abs(s.count - 16000) < 200)
  }
}

@Suite struct VoiceCheckTests {
  @Test func promptsForKennysLanguages() {
    let p = VoiceCheck.prompts(for: ["yue", "en"])
    #expect(p.map(\.kind) == ["yue", "en", "mixed"])
    #expect(p[0].text == "我聽日下晝三點同客開會，記得幫我準備份報價單。")
    #expect(p[1].text == "Please send the updated proposal to the client before Friday.")
    #expect(p[2].text == "今晚 send 份 deck 俾 client，順手 check 埋 GitHub 個 PR。")
  }

  @Test func promptsAdaptToOtherSets() {
    #expect(VoiceCheck.prompts(for: ["en"]).map(\.kind) == ["en"])
    #expect(VoiceCheck.prompts(for: ["ja", "en"]).map(\.kind) == ["ja", "en"])
    #expect(VoiceCheck.prompts(for: ["fr", "en"]).map(\.kind) == ["en"])    // no French sentence: skipped
    #expect(VoiceCheck.prompts(for: ["zh", "yue", "en"]).map(\.kind) == ["zh", "yue", "mixed"])
    #expect(VoiceCheck.prompts(for: []).map(\.kind) == ["yue", "en", "mixed"])  // Auto: the default pair
    #expect(VoiceCheck.prompts(for: ["xx"]).map(\.kind) == ["en"])
  }

  @Test func normalizeIgnoresPunctuationSpacingCaseAndScript() {
    #expect(VoiceCheck.normalize("Hello, World!") == "helloworld")
    #expect(VoiceCheck.normalize("今晚 send 份 deck，") == VoiceCheck.normalize("今晚send份Deck"))
    #expect(VoiceCheck.normalize("我明天下午三点和客户开会") == VoiceCheck.normalize("我明天下午三點和客戶開會"))
  }

  @Test func characterErrorRate() {
    let ref = "我聽日下晝三點同客開會，記得幫我準備份報價單。"
    #expect(VoiceCheck.characterErrorRate(reference: ref, heard: ref) == 0)
    #expect(VoiceCheck.characterErrorRate(reference: ref, heard: "我听日下昼三点同客开会 记得帮我准备份报价单") == 0)  // Simplified, no punctuation
    let one = VoiceCheck.characterErrorRate(reference: "abcdefghij", heard: "abcdefghiX")
    #expect(abs(one - 0.1) < 1e-9)
    #expect(VoiceCheck.characterErrorRate(reference: "abcd", heard: "") == 1)
    #expect(VoiceCheck.characterErrorRate(reference: "", heard: "") == 0)
    #expect(VoiceCheck.characterErrorRate(reference: "ab", heard: "abcdef") == 2)
    #expect(VoiceCheck.percent(0.126) == "13%")
  }

  @Test func missedWordsAreTheLatinTokensTheTranscriptLost() {
    let ref = VoiceCheck.mixedSentence
    let heard = "今晚 send 份 deck 俾 client 順手 check 埋 get hub 個 PR"
    #expect(VoiceCheck.missedWords(reference: ref, heard: heard) == ["GitHub"])
    #expect(VoiceCheck.missedWords(reference: ref, heard: "今晚sent份台俾client順手chat埋GitHub個pr") == ["send", "deck", "check"])
    #expect(VoiceCheck.missedWords(reference: ref, heard: ref).isEmpty)
    #expect(VoiceCheck.missedWords(reference: "a 我 b", heard: "").isEmpty)  // single letters are not words
  }
}
