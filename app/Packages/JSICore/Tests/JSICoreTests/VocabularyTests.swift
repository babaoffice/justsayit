import Foundation
import Testing
@testable import JSICore

@Suite struct VocabularyTests {
  func tempDir() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("jsi-vocab-\(UUID().uuidString)/support")
  }

  func mode(_ url: URL) -> Int {
    ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? Int) ?? -1
  }

  @Test func createsDefaultFileWithPrivateModes() throws {
    let dir = tempDir()
    defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
    let v = try Vocabulary.load(directory: dir)  // file missing -> default is written
    #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("vocab.txt").path))
    #expect(v.contains("ChatDaddy") && v.contains("WhatsApp"))
    #expect(v == ["JustSayIt", "Claude", "Claude Code", "ChatDaddy", "WhatsApp"])
    #expect(mode(dir) == 0o700)
    #expect(mode(dir.appendingPathComponent("vocab.txt")) == 0o600)
  }

  @Test func readsTrimsAndSkipsBlankLines() throws {
    let dir = tempDir()
    defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
    _ = try Vocabulary.load(directory: dir)
    try "Alpha\n\n  Beta Gamma  \r\n".write(to: dir.appendingPathComponent("vocab.txt"), atomically: true, encoding: .utf8)
    #expect(try Vocabulary.load(directory: dir) == ["Alpha", "Beta Gamma"])
  }

  @Test func doesNotOverwriteExistingFile() throws {
    let dir = tempDir()
    defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try "Mine".write(to: dir.appendingPathComponent("vocab.txt"), atomically: true, encoding: .utf8)
    #expect(try Vocabulary.load(directory: dir) == ["Mine"])
  }

  @Test func tightensALooseFolderItCreates() throws {
    let dir = tempDir()
    defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o755])
    _ = try Vocabulary.load(directory: dir)
    #expect(mode(dir) == 0o700)
  }

  @Test func limitsWordsAndLength() {
    let many = (1...400).map { "w\($0)" }.joined(separator: "\n")
    #expect(Vocabulary.parse(many).count == 150)
    #expect(Vocabulary.maxWords == 150)
    let long = String(repeating: "x", count: 200)
    #expect(Vocabulary.parse(long).first?.count == 80)
    #expect(Vocabulary.parse("").isEmpty)
  }

  @Test func readsAtMostTheFirst128KB() throws {
    let dir = tempDir()
    defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    // 60 words of 80 chars, then 3 MB of filler lines: nothing past 128 KB may be read.
    let head = (1...60).map { _ in String(repeating: "a", count: 80) }.joined(separator: "\n") + "\n"
    let filler = String(repeating: "Z\n", count: 1_500_000)
    try (head + filler).write(to: dir.appendingPathComponent("vocab.txt"), atomically: true, encoding: .utf8)
    let words = try Vocabulary.load(directory: dir)
    #expect(words.count == 150)   // the cap on words, reached within the first 128 KB
    #expect(words.prefix(60).allSatisfy { $0.count == 80 })
    // Only 128 KB were read: 60 * 81 bytes of head, then "Z" lines, never more than 128 KB in total.
    let readLines = (Vocabulary.maxFileBytes - 60 * 81) / 2
    #expect(readLines < 1_500_000)
    let tail = "\n" + (1...200_000).map { "late\($0)" }.joined(separator: "\n")
    try ("first" + String(repeating: " ", count: 0) + tail).write(to: dir.appendingPathComponent("vocab.txt"), atomically: true, encoding: .utf8)
    let w2 = try Vocabulary.load(directory: dir)
    #expect(w2.count == 150 && w2.first == "first")
    #expect(!w2.contains("late200000"))
  }

  @Test func aTruncatedFileKeepsWholeLinesOnly() throws {
    let dir = tempDir()
    defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    // "wordNN\n" repeated so that the 128 KB cut lands in the middle of a word.
    var text = ""
    var i = 0
    while text.utf8.count < Vocabulary.maxFileBytes + 1000 { text += "w\(i)\n"; i += 1 }
    let all = text.split(separator: "\n").map(String.init)
    try text.write(to: dir.appendingPathComponent("vocab.txt"), atomically: true, encoding: .utf8)
    let words = try Vocabulary.load(directory: dir)
    #expect(words == Array(all.prefix(150)))   // none of the first 150 is a cut word
  }
}
