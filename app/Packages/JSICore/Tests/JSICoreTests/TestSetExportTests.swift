import Foundation
import Testing
@testable import JSICore

private func tempRoot() -> URL {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("jsi-testset-\(UUID().uuidString)", isDirectory: true)
  try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  return root
}

private func item(_ text: String, at t: TimeInterval, audio: URL? = nil, trueLang: String? = "yue", note: String? = nil) -> TestSetItem {
  TestSetItem(id: UUID(), date: Date(timeIntervalSince1970: t), mode: "spoken", detectedLang: "zh", trueLang: trueLang,
              text: text, correctText: text + "!", note: note, speechSeconds: 3.5, audioURL: audio)
}

private func jsonLines(_ folder: URL) throws -> [[String: Any]] {
  let text = try String(contentsOf: folder.appendingPathComponent("items.jsonl"), encoding: .utf8)
  return try text.split(separator: "\n").map { try JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any] }
}

@Suite struct TestSetExportTests {
  @Test func folderNameUsesDateAndTime() {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "Asia/Hong_Kong")!
    let d = cal.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 7, minute: 5))!
    #expect(TestSetExporter.folderName(now: d, timeZone: cal.timeZone) == "JustSayIt-testset-2026-12-09-0705")
  }

  @Test func summaryText() {
    let r = TestSetExporter.Result(folder: URL(fileURLWithPath: "/x"), count: 12, withAudio: 10)
    #expect(TestSetExporter.summary(r) == "Exported 12 (10 with audio)")
  }

  @Test func lineHasEveryKeyAndNullsForMissingValues() throws {
    let i = TestSetItem(id: UUID(), date: Date(timeIntervalSince1970: 1_800_000_000), mode: "written", detectedLang: nil,
                        trueLang: nil, text: "今日 meeting", correctText: nil, note: nil, speechSeconds: 2, audioURL: nil)
    let line = try TestSetExporter.line(for: i, audio: nil)
    #expect(!line.contains("\n"))
    let o = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    #expect(Set(o.keys) == ["id", "date", "mode", "detectedLang", "trueLang", "text", "correctText", "note", "audio", "speechSeconds"])
    #expect(o["id"] as? String == i.id.uuidString)
    #expect(o["mode"] as? String == "written")
    #expect(o["text"] as? String == "今日 meeting")
    #expect(o["detectedLang"] is NSNull && o["trueLang"] is NSNull && o["correctText"] is NSNull)
    #expect(o["note"] is NSNull && o["audio"] is NSNull)
    #expect(o["speechSeconds"] as? Double == 2)
    let f = ISO8601DateFormatter()
    #expect(f.date(from: o["date"] as! String) == i.date)
  }

  @Test func exportWritesLinesAndCopiesAudio() throws {
    let root = tempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let src = root.appendingPathComponent("source.m4a")
    try Data("fake audio".utf8).write(to: src)
    let parent = root.appendingPathComponent("out")
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

    let withAudio = item("with audio", at: 2000, audio: src, note: "ChatDaddy was dropped")
    let noAudio = item("no audio", at: 1000, trueLang: "mixed")
    let missingFile = item("file is gone", at: 3000, audio: root.appendingPathComponent("gone.m4a"))
    let r = try TestSetExporter.export([withAudio, missingFile, noAudio], into: parent,
                                       now: Date(timeIntervalSince1970: 1_800_000_000), timeZone: TimeZone(identifier: "UTC")!)

    #expect(r.count == 3 && r.withAudio == 1)
    #expect(r.folder.deletingLastPathComponent().standardizedFileURL == parent.standardizedFileURL)
    #expect(r.folder.lastPathComponent.hasPrefix("JustSayIt-testset-"))
    let lines = try jsonLines(r.folder)
    #expect(lines.map { $0["text"] as? String } == ["no audio", "with audio", "file is gone"])   // oldest first
    #expect(lines[0]["trueLang"] as? String == "mixed" && lines[0]["audio"] is NSNull)
    #expect(lines[1]["audio"] as? String == "audio/\(withAudio.id.uuidString).m4a")
    #expect(lines[1]["note"] as? String == "ChatDaddy was dropped")
    #expect(lines[1]["correctText"] as? String == "with audio!")
    #expect(lines[1]["detectedLang"] as? String == "zh")
    #expect(lines[2]["audio"] is NSNull)
    let copied = r.folder.appendingPathComponent("audio/\(withAudio.id.uuidString).m4a")
    #expect(try Data(contentsOf: copied) == Data("fake audio".utf8))
    let audioNames = try FileManager.default.contentsOfDirectory(atPath: r.folder.appendingPathComponent("audio").path)
    #expect(audioNames == ["\(withAudio.id.uuidString).m4a"])
    #expect(FileManager.default.fileExists(atPath: src.path))   // copied, never moved
  }

  @Test func secondExportInTheSameMinuteGetsANewFolder() throws {
    let root = tempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let a = try TestSetExporter.export([item("a", at: 1)], into: root, now: now, timeZone: TimeZone(identifier: "UTC")!)
    let b = try TestSetExporter.export([item("b", at: 1)], into: root, now: now, timeZone: TimeZone(identifier: "UTC")!)
    #expect(a.folder != b.folder)
    #expect(b.folder.lastPathComponent == a.folder.lastPathComponent + "-2")
    #expect(try jsonLines(a.folder).first?["text"] as? String == "a")
  }

  @Test func noAudioFolderWhenNothingHasAudio() throws {
    let root = tempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let r = try TestSetExporter.export([item("a", at: 1)], into: root)
    #expect(r.withAudio == 0)
    #expect(!FileManager.default.fileExists(atPath: r.folder.appendingPathComponent("audio").path))
  }

  @Test func unwritableParentThrowsAndLeavesNothing() throws {
    let root = tempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let missing = root.appendingPathComponent("no-such-folder")
    #expect(throws: (any Error).self) { try TestSetExporter.export([item("a", at: 1)], into: missing) }
    #expect(!FileManager.default.fileExists(atPath: missing.path))
  }
}
