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
    #expect(Vocabulary.parse(many).count == 300)
    let long = String(repeating: "x", count: 200)
    #expect(Vocabulary.parse(long).first?.count == 80)
    #expect(Vocabulary.parse("").isEmpty)
  }
}
