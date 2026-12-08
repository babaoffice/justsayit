import Foundation
import Testing
@testable import JSICore

/// Stamp (ctime + inode), lstat, 0600 stamp file, and the check right before a model loads.
@MainActor
@Suite struct ModelIntegrityTests {
  let dir: URL

  init() throws {
    dir = FileManager.default.temporaryDirectory.appendingPathComponent("jsi-integrity-\(UUID().uuidString)/models")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  }

  func cleanup() { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }

  func entry(_ path: String, data: Data, id: String = "m") -> ModelEntry {
    ModelEntry(id: id, url: "https://example.invalid/\(id)", sha256: hex(data), bytes: Int64(data.count), relativePath: path)
  }

  func install(_ e: ModelEntry, _ data: Data) throws -> URL {
    let url = dir.appendingPathComponent(e.relativePath)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
    return url
  }

  func manager(_ entries: [ModelEntry]) -> ModelManager {
    ModelManager(manifest: ModelManifest(entries: entries), modelsDirectory: dir)
  }

  /// Replaces the bytes with different bytes of the same length and puts the old mtime back.
  func swapKeepingMtime(_ url: URL, with data: Data) throws {
    let old = try #require(ModelFiles.identity(of: url))
    try data.write(to: url)
    let t = timespec(tv_sec: Int(old.mtimeNs / 1_000_000_000), tv_nsec: Int(old.mtimeNs % 1_000_000_000))
    var times = [t, t]
    #expect(utimensat(AT_FDCWD, url.path, &times, 0) == 0)
  }

  // MARK: 1. identity

  @Test func identityRefusesSymlinksAndHasCtimeAndInode() throws {
    defer { cleanup() }
    let real = dir.appendingPathComponent("real.bin")
    try sampleData(1000).write(to: real)
    let link = dir.appendingPathComponent("link.bin")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
    let id = try #require(ModelFiles.identity(of: real))
    #expect(id.size == 1000 && id.ctimeNs > 0 && id.inode > 0)
    #expect(ModelFiles.identity(of: link) == nil)
    #expect(ModelFiles.identity(of: dir) == nil)
    #expect(ModelFiles.identity(of: dir.appendingPathComponent("nope")) == nil)
  }

  @Test func symlinkedModelIsNotPresent() async throws {
    defer { cleanup() }
    let data = sampleData(5000, seed: 3)
    let e = entry("a.bin", data: data)
    let outside = dir.deletingLastPathComponent().appendingPathComponent("outside.bin")
    try data.write(to: outside)
    try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("a.bin"), withDestinationURL: outside)
    let m = manager([e])
    // The symlink is not accepted as the model: the manager tries to download it (and fails: the address is fake).
    #expect(await m.ensureAll() == false)
    #expect(m.hashCount == 0)
  }

  @Test func oldStampWithoutCtimeAndInodeDecodesAndForcesOneRehash() async throws {
    defer { cleanup() }
    let data = sampleData(20_000, seed: 4)
    let e = entry("a.bin", data: data)
    let url = try install(e, data)
    let id = try #require(ModelFiles.identity(of: url))
    // a stamp file from the old version: size, mtime and sha256 only
    let old = #"{"a.bin":{"mtimeNs":\#(id.mtimeNs),"sha256":"\#(e.sha256)","size":\#(id.size)}}"#
    try Data(old.utf8).write(to: dir.appendingPathComponent(".verified.json"))
    let loaded = ModelFiles.StampFile(directory: dir)
    #expect(loaded.stamps["a.bin"]?.ctimeNs == nil)
    #expect(loaded.stamps["a.bin"]?.matches(id) == false)

    let first = manager([e])
    #expect(await first.ensureAll())
    #expect(first.hashCount == 1)  // one re-hash, no error
    let second = manager([e])
    #expect(await second.ensureAll())
    #expect(second.hashCount == 0)  // and the new stamp is trusted
    let upgraded = ModelFiles.StampFile(directory: dir).stamps["a.bin"]
    #expect(upgraded?.ctimeNs != nil && upgraded?.inode != nil)
  }

  @Test func swapKeepingSizeAndMtimeForcesRehash() async throws {
    defer { cleanup() }
    let good = sampleData(30_000, seed: 5), evil = sampleData(30_000, seed: 6)
    let e = entry("a.bin", data: good)
    let url = try install(e, good)
    #expect(await manager([e]).ensureAll())
    try swapKeepingMtime(url, with: evil)
    let before = try #require(ModelFiles.identity(of: url))
    let stamp = try #require(ModelFiles.StampFile(directory: dir).stamps["a.bin"])
    #expect(stamp.size == before.size && stamp.mtimeNs == before.mtimeNs)  // size and mtime alone would be fooled
    #expect(!stamp.matches(before))                                         // ctime (or inode) gives it away

    let m = manager([e])
    _ = await m.ensureAll()  // it tries to re-download the (fake) address and fails, but it must have hashed first
    #expect(m.hashCount >= 1)
  }

  // MARK: 2. stamp file permissions

  @Test func stampFileIsWrittenWithMode0600() throws {
    defer { cleanup() }
    // a leftover temp file with loose permissions must not leak into the new one
    let tmp = dir.appendingPathComponent(".verified.json.tmp")
    FileManager.default.createFile(atPath: tmp.path, contents: Data("x".utf8), attributes: [.posixPermissions: 0o644])
    var f = ModelFiles.StampFile(directory: dir)
    f.stamps["a"] = .init(size: 1, mtimeNs: 2, sha256: "abc", ctimeNs: 3, inode: 4)
    f.save()
    let perms = try FileManager.default.attributesOfItem(atPath: f.url.path)[.posixPermissions] as? Int
    #expect(perms == 0o600)
    #expect(!FileManager.default.fileExists(atPath: tmp.path))
    #expect(ModelFiles.StampFile(directory: dir).stamps["a"] == f.stamps["a"])
  }

  // MARK: 3. check right before load

  @Test func verifyBeforeLoadAcceptsTheVerifiedFile() async throws {
    defer { cleanup() }
    let data = sampleData(40_000, seed: 7)
    let e = entry("m/a.bin", data: data)
    let url = try install(e, data)
    let mf = ModelManifest(entries: [e])
    #expect(await manager([e]).ensureAll())
    try ModelIntegrity.verifyBeforeLoad(url, modelsDirectory: dir, manifest: mf)
  }

  @Test func verifyBeforeLoadWithoutStampRehashesAndRecords() throws {
    defer { cleanup() }
    let data = sampleData(10_000, seed: 8)
    let e = entry("a.bin", data: data)
    let url = try install(e, data)
    try ModelIntegrity.verifyBeforeLoad(url, modelsDirectory: dir, manifest: ModelManifest(entries: [e]))
    let id = try #require(ModelFiles.identity(of: url))
    #expect(ModelFiles.StampFile(directory: dir).stamps["a.bin"]?.matches(id) == true)
  }

  @Test func verifyBeforeLoadRefusesSwapThatKeepsSizeAndMtime() async throws {
    defer { cleanup() }
    let good = sampleData(50_000, seed: 9), evil = sampleData(50_000, seed: 10)
    let e = entry("a.bin", data: good, id: "speech")
    let url = try install(e, good)
    let mf = ModelManifest(entries: [e])
    #expect(await manager([e]).ensureAll())
    try swapKeepingMtime(url, with: evil)
    #expect(throws: ModelIntegrityError.changed("speech")) {
      try ModelIntegrity.verifyBeforeLoad(url, modelsDirectory: dir, manifest: mf)
    }
    // putting the right bytes back is accepted again (it is re-hashed, and the stamp renewed)
    try swapKeepingMtime(url, with: good)
    try ModelIntegrity.verifyBeforeLoad(url, modelsDirectory: dir, manifest: mf)
  }

  @Test func verifyBeforeLoadRefusesSymlinkMissingWrongSizeAndUnknownFiles() throws {
    defer { cleanup() }
    let data = sampleData(8_000, seed: 11)
    let e = entry("a.bin", data: data, id: "vad")
    let mf = ModelManifest(entries: [e])
    let url = dir.appendingPathComponent("a.bin")
    #expect(throws: ModelIntegrityError.missing("vad")) {
      try ModelIntegrity.verifyBeforeLoad(url, modelsDirectory: dir, manifest: mf)
    }
    let real = try install(entry("real.bin", data: data), data)
    try FileManager.default.createSymbolicLink(at: url, withDestinationURL: real)
    #expect(throws: ModelIntegrityError.missing("vad")) {
      try ModelIntegrity.verifyBeforeLoad(url, modelsDirectory: dir, manifest: mf)
    }
    try FileManager.default.removeItem(at: url)
    try (data + Data([1])).write(to: url)
    #expect(throws: ModelIntegrityError.changed("vad")) {
      try ModelIntegrity.verifyBeforeLoad(url, modelsDirectory: dir, manifest: mf)
    }
    #expect(throws: ModelIntegrityError.notInManifest("other.bin")) {
      try ModelIntegrity.verifyBeforeLoad(dir.appendingPathComponent("other.bin"), modelsDirectory: dir, manifest: mf)
    }
  }
}
