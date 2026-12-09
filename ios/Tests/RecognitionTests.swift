import JSICore
import XCTest

@testable import JustSayIt

/// Proves the pieces work on iOS: the shared text rules, and SenseVoice (through sherpa-onnx) on the sample WAVs.
/// The SenseVoice tests need the models (downloaded here through the app's own ModelManager if missing, 240 MB, SHA-256
/// checked) and the WAVs from `tools/fetch-testdata.sh` (path in the JSI_TESTWAVS environment variable).
final class RecognitionTests: XCTestCase {
  // MARK: text rules (JSICore on iOS)

  func testSharedTextRulesRunOnIOS() {
    // Simplified -> Traditional, Cantonese spelling, numbers.
    XCTAssertEqual(SpeechPipeline.finalText("开放时间早上", lang: "zh"), "開放時間早上")
    XCTAssertEqual(SpeechPipeline.finalText("但系真系唔得", lang: "yue"), "但係真係唔得")   // Cantonese spelling
    XCTAssertEqual(SpeechPipeline.dropNonSpeechTags("[BLANK_AUDIO]"), "")
  }

  func testManifestListsOnlyWhatThePhoneUses() throws {
    let m = try ModelFiles.manifest()
    XCTAssertEqual(Set(m.entries.map(\.id)), ["vad", "sensevoice", "sensevoice-tokens"])
    XCTAssertTrue(m.entries.allSatisfy(\.isPinned), "every model must have a pinned hash and size")
  }

  func testSupportDirectoryIsInsideTheSandbox() {
    XCTAssertTrue(JSIPaths.modelsDirectory.path.contains("Application Support/JustSayIt/models"))
  }

  // MARK: SenseVoice on the sample WAVs

  @MainActor
  private func readyPipeline() async throws -> SpeechPipeline {
    let files = try ModelFiles()
    if !files.speechInstalled {
      var dir = JSIPaths.supportDirectory
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      var v = URLResourceValues(); v.isExcludedFromBackup = true
      try? dir.setResourceValues(v)
      let mgr = ModelManager(manifest: files.manifest)
      let ok = await mgr.ensureAll()
      XCTAssertTrue(ok, "model download failed: \(mgr.status)")
    }
    XCTAssertTrue(files.speechInstalled)
    let p = SpeechPipeline(files: files)
    try await p.loadSenseVoice()
    return p
  }

  private func wav(_ name: String) throws -> [Float] {
    guard let dir = ProcessInfo.processInfo.environment["JSI_TESTWAVS"] else { throw XCTSkip("JSI_TESTWAVS is not set") }
    let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name).wav")
    guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("run tools/fetch-testdata.sh first") }
    return try XCTUnwrap(AppModel.readWav(url))
  }

  func testSenseVoiceRecognisesMandarinCantoneseAndEnglish() async throws {
    let pipeline = try await readyPipeline()
    var report: [String] = []
    for (name, langs, expect) in [("zh", ["zh"], "9"), ("yue", ["yue", "en"], ""), ("en", ["en"], "gold"), ("ja", ["en"], ""), ("ko", ["en"], "")] as [(String, [String], String)] {
      let samples = try wav(name)
      let t = try await pipeline.transcribe(samples, languages: langs, plan: nil, style: .off, allowDeviceFallback: false)
      report.append("\(name): lang=\(t.lang) asr=\(t.asrMs)ms speech=\(String(format: "%.1f", t.speechSeconds))s text=\(t.text)")
      XCTAssertFalse(t.text.isEmpty, "\(name).wav gave no text")
      XCTAssertEqual(t.via, "device")
      if !expect.isEmpty { XCTAssertTrue(t.text.contains(expect), "\(name).wav: expected '\(expect)' in '\(t.text)'") }
    }
    print("JSI-SENSEVOICE-REPORT\n" + report.joined(separator: "\n"))
    // Keep the proof where the Mac can read it (the simulator shares the host's /tmp).
    try? report.joined(separator: "\n").write(toFile: "/tmp/jsi-sensevoice-report.txt", atomically: true, encoding: .utf8)
  }

  func testSilenceGivesNoText() async throws {
    let pipeline = try await readyPipeline()
    let t = try await pipeline.transcribe([Float](repeating: 0, count: 16000 * 2), languages: ["en"], plan: nil, style: .off, allowDeviceFallback: false)
    XCTAssertEqual(t.text, "")
  }
}
