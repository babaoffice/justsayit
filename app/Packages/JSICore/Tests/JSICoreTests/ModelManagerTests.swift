import Combine
import CryptoKit
import Foundation
import Testing
@testable import JSICore

func hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

/// Deterministic pseudo-random bytes, so a wrong byte offset is noticed.
func sampleData(_ count: Int, seed: UInt64 = 1) -> Data {
  var x = seed
  return Data((0..<count).map { _ in
    x = x &* 6364136223846793005 &+ 1442695040888963407
    return UInt8(truncatingIfNeeded: x >> 33)
  })
}

@Suite struct ManifestTests {
  @Test func bundledManifestHasTheFourModels() throws {
    let m = try ModelManifest.bundled()
    #expect(m.entries.map(\.id) == ["vad", "sensevoice", "sensevoice-tokens", "whisper", "llm"])
    let base = "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17"
    #expect(m.entry("vad")?.relativePath == "vad/silero_vad_v5.onnx")
    #expect(m.entry("sensevoice")?.relativePath == "\(base)/model.int8.onnx")
    #expect(m.entry("sensevoice-tokens")?.relativePath == "\(base)/tokens.txt")
    #expect(m.entry("whisper")?.relativePath == "whisper/ggml-large-v3-turbo-q5_0.bin")
    #expect(m.entry("llm")?.relativePath == "llm/Qwen3-4B-Instruct-2507-Q4_K_M.gguf")
    for e in m.entries {
      #expect(e.url.hasPrefix("https://"))
      #expect(e.isPinned && e.bytes ?? 0 > 0)
    }
    #expect(m.entry("whisper")?.bytes == 574_041_195 && m.entry("llm")?.bytes == 2_497_281_120)
    #expect(m.entry("vad")?.sha256 == "6b99cbfd39246b6706f98ec13c7c50c6b299181f2474fa05cbc8046acc274396")
    #expect(m.entry("sensevoice")?.url == "https://huggingface.co/csukuangfj/\(base)/resolve/2365baeacb507f821a0c8120fcee3d484dba7a07/model.int8.onnx")
    #expect(m.entry("sensevoice-tokens")?.url.hasSuffix("/2365baeacb507f821a0c8120fcee3d484dba7a07/tokens.txt") == true)
    #expect(m.entry("vad")?.url == "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad_v5.onnx")
    #expect(m.entry("whisper")?.url == "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-large-v3-turbo-q5_0.bin")
    #expect(m.entry("llm")?.url == "https://huggingface.co/unsloth/Qwen3-4B-Instruct-2507-GGUF/resolve/a06e946bb6b655725eafa393f4a9745d460374c9/Qwen3-4B-Instruct-2507-Q4_K_M.gguf")
  }

  @Test func decodesNumbersAndRoundTrips() throws {
    let hash = String(repeating: "ab", count: 32)
    let json = #"[{"id":"a","url":"https://x/y","sha256":"\#(hash)","bytes":1234,"relativePath":"d/a.bin"}]"#
    let m = try ModelManifest(json: Data(json.utf8))
    #expect(m.entries[0].bytes == 1234 && m.entries[0].isPinned)
    let again = try JSONDecoder().decode([ModelEntry].self, from: JSONEncoder().encode(m.entries))
    #expect(again == m.entries)
  }

  @Test(arguments: ["../x", "/abs/x", "a/../x", "a//b", ""])
  func rejectsUnsafePaths(_ path: String) {
    let json = #"[{"id":"a","url":"https://x/y","sha256":"TODO","bytes":"TODO","relativePath":"\#(path)"}]"#
    #expect(throws: ModelError.self) { try ModelManifest(json: Data(json.utf8)) }
  }

  @Test func rejectsDuplicateIds() {
    let one = #"{"id":"a","url":"https://x/y","sha256":"TODO","bytes":"TODO","relativePath":"a"}"#
    #expect(throws: ModelError.self) { try ModelManifest(json: Data("[\(one),\(one)]".utf8)) }
  }
}

@MainActor
@Suite struct ModelManagerTests {
  let server: TestHTTPServer
  let dir: URL

  init() throws {
    server = try TestHTTPServer()
    dir = FileManager.default.temporaryDirectory.appendingPathComponent("jsi-models-\(UUID().uuidString)/models")
  }

  func cleanup() {
    server.stop()
    try? FileManager.default.removeItem(at: dir.deletingLastPathComponent())
  }

  func entry(_ id: String, path: String, data: Data, route: String? = nil, pinned: Bool = true) -> ModelEntry {
    ModelEntry(id: id, url: server.base + (route ?? "/\(id)"), sha256: pinned ? hex(data) : "TODO",
               bytes: pinned ? Int64(data.count) : nil, relativePath: path)
  }

  func manager(_ entries: [ModelEntry], unpinned: Bool = false, insecure: Bool = true) -> ModelManager {
    ModelManager(manifest: ModelManifest(entries: entries), modelsDirectory: dir,
                 allowUnpinned: unpinned, allowInsecureLoopbackForTesting: insecure)
  }

  func errorText(_ s: ModelManager.Status) -> String? {
    if case .error(let t) = s { return t }
    return nil
  }

  func file(_ e: ModelEntry) -> URL { dir.appendingPathComponent(e.relativePath) }

  func partFiles() -> [String] {
    let e = FileManager.default.enumerator(atPath: dir.path)
    return (e?.allObjects as? [String] ?? []).filter { $0.hasSuffix(".part") }
  }

  // MARK: success

  @Test func downloadsVerifiesAndInstalls() async throws {
    defer { cleanup() }
    let a = sampleData(100_000, seed: 1), b = sampleData(300_000, seed: 2)
    let ea = entry("a", path: "x/a.bin", data: a), eb = entry("b", path: "deep/er/b.bin", data: b)
    server.set("/a", .body(a)); server.set("/b", .body(b))
    let m = manager([ea, eb])
    var seen: [ModelManager.Status] = []
    let cancellable = m.$status.sink { seen.append($0) }
    defer { cancellable.cancel() }

    #expect(m.status == .loading)
    #expect(await m.ensureAll())
    #expect(m.status == .ready)
    #expect(try Data(contentsOf: file(ea)) == a)
    #expect(try Data(contentsOf: file(eb)) == b)
    #expect(partFiles().isEmpty)
    #expect(m.fileURL(for: "b") == file(eb) && m.fileURL(for: "nope") == nil)
    // the folder is private
    let perms = try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? Int
    #expect(perms == 0o700)

    // progress: never goes backwards, stays within 0...1, names what is downloading, ends at ready
    var last = 0.0
    var details = Set<String>()
    for s in seen {
      if case .downloading(let p, let d) = s {
        #expect(p >= last - 1e-9 && p <= 1)
        last = p
        details.insert(d)
      }
    }
    #expect(details.contains("Voice detection model") == false)
    #expect(details.contains("Model a") && details.contains("Model b"))
    #expect(last > 0.2)  // a (25 % of the bytes) is done before b starts
    #expect(seen.last == .ready)
  }

  @Test func progressIsWeightedByBytes() async throws {
    defer { cleanup() }
    let a = sampleData(100_000, seed: 3), b = sampleData(300_000, seed: 4)
    let ea = entry("a", path: "a.bin", data: a), eb = entry("b", path: "b.bin", data: b)
    server.set("/a", .body(a)); server.set("/b", .body(b))
    let m = manager([ea, eb])
    var seen: [ModelManager.Status] = []
    let c = m.$status.sink { seen.append($0) }
    defer { c.cancel() }
    #expect(await m.ensureAll())
    // When b starts, a is complete: progress is 100000 / 400000, not 1 / 2.
    let atStartOfB = seen.compactMap { s -> Double? in
      if case .downloading(let p, "Model b") = s { return p }
      return nil
    }.first
    #expect(atStartOfB != nil)
    #expect(abs((atStartOfB ?? 0) - 0.25) < 0.001)
  }

  // MARK: failures

  @Test func hashMismatchInstallsNothingAndRemovesPart() async throws {
    defer { cleanup() }
    let good = sampleData(50_000, seed: 5)
    var bad = good
    bad[1000] ^= 0xFF  // same size, different content
    var e = entry("a", path: "x/a.bin", data: good)
    e.sha256 = hex(good)
    server.set("/a", .body(bad))
    let m = manager([e])
    #expect(await m.ensureAll() == false)
    #expect(errorText(m.status)?.contains("integrity check") == true)
    #expect(!FileManager.default.fileExists(atPath: file(e).path))
    #expect(partFiles().isEmpty)
  }

  @Test func sizeMismatchInstallsNothing() async throws {
    defer { cleanup() }
    let data = sampleData(50_000, seed: 6)
    var e = entry("a", path: "a.bin", data: data)
    e.bytes = 40_000  // manifest says smaller than what the server sends
    server.set("/a", .body(data))
    let m = manager([e])
    #expect(await m.ensureAll() == false)
    #expect(errorText(m.status) != nil)
    #expect(!FileManager.default.fileExists(atPath: file(e).path))
    #expect(partFiles().isEmpty)
  }

  @Test func redirectToHttpIsRefused() async throws {
    defer { cleanup() }
    let data = sampleData(10_000, seed: 7)
    let e = entry("a", path: "a.bin", data: data)
    server.set("/a", .redirect("http://example.invalid/model.bin"))
    let m = manager([e])
    #expect(await m.ensureAll() == false)
    #expect(errorText(m.status)?.contains("redirect") == true)
    #expect(!FileManager.default.fileExists(atPath: file(e).path))
    #expect(partFiles().isEmpty)
    #expect(server.requests.map(\.path) == ["/a"])  // nothing was fetched from the redirect target
  }

  @Test func redirectToFileSchemeIsRefused() async throws {
    defer { cleanup() }
    let e = entry("a", path: "a.bin", data: sampleData(10, seed: 8))
    server.set("/a", .redirect("file:///etc/passwd"))
    let m = manager([e])
    #expect(await m.ensureAll() == false)
    #expect(errorText(m.status) != nil)  // URLSession itself refuses a redirect to file:
    #expect(!FileManager.default.fileExists(atPath: file(e).path))
  }

  @Test func plainHttpIsRefusedUnlessTestModeIsOn() async throws {
    defer { cleanup() }
    let data = sampleData(10_000, seed: 9)
    let e = entry("a", path: "a.bin", data: data)
    server.set("/a", .body(data))
    let m = manager([e], insecure: false)
    #expect(await m.ensureAll() == false)
    #expect(errorText(m.status)?.contains("HTTPS") == true)
    #expect(server.requests.isEmpty)
  }

  @Test func httpErrorStatusIsAnError() async throws {
    defer { cleanup() }
    let e = entry("a", path: "a.bin", data: sampleData(10, seed: 10))
    server.set("/a", .status(503))
    let m = manager([e])
    #expect(await m.ensureAll() == false)
    #expect(errorText(m.status)?.contains("503") == true)
    let m2 = manager([entry("b", path: "b.bin", data: sampleData(10, seed: 10), route: "/missing")])
    #expect(await m2.ensureAll() == false)
    #expect(errorText(m2.status)?.contains("404") == true)
  }

  @Test func errorMessageHasNoHomePath() async throws {
    defer { cleanup() }
    let e = entry("a", path: "a.bin", data: sampleData(10, seed: 11))
    server.set("/a", .status(500))
    let m = manager([e])
    _ = await m.ensureAll()
    #expect(errorText(m.status)?.contains(NSHomeDirectory()) == false)
  }

  // MARK: unpinned

  @Test func refusesTodoHashesUnlessAllowed() async throws {
    defer { cleanup() }
    let data = sampleData(20_000, seed: 12)
    let e = entry("a", path: "a.bin", data: data, pinned: false)
    server.set("/a", .body(data))
    let m = manager([e])
    #expect(await m.ensureAll() == false)
    #expect(errorText(m.status)?.contains("pinned") == true)
    #expect(server.requests.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: file(e).path))

    let dev = manager([e], unpinned: true)
    #expect(await dev.ensureAll())
    #expect(dev.status == .ready)
    #expect(try Data(contentsOf: file(e)) == data)
  }

  @Test func unpinnedFileOnDiskDoesNotCountAsPresent() async throws {
    defer { cleanup() }
    let e = entry("a", path: "a.bin", data: Data([1]), pinned: false)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data([1, 2, 3]).write(to: file(e))
    let m = manager([e])
    #expect(await m.ensureAll() == false)
    #expect(errorText(m.status)?.contains("pinned") == true)
  }

  // MARK: stamp cache

  @Test func existingGoodFileIsHashedOnceThenTrusted() async throws {
    defer { cleanup() }
    let data = sampleData(80_000, seed: 13)
    let e = entry("a", path: "x/a.bin", data: data)
    try FileManager.default.createDirectory(at: file(e).deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: file(e))

    let first = manager([e])
    #expect(await first.ensureAll())
    #expect(first.hashCount == 1)
    #expect(server.requests.isEmpty)  // nothing downloaded
    #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(".verified.json").path))

    let second = manager([e])  // "next launch"
    #expect(await second.ensureAll())
    #expect(second.hashCount == 0)  // the stamp (size + mtime) is enough
    #expect(second.status == .ready)
  }

  @Test func installedFileIsNotHashedAgainNextLaunch() async throws {
    defer { cleanup() }
    let data = sampleData(60_000, seed: 14)
    let e = entry("a", path: "a.bin", data: data)
    server.set("/a", .body(data))
    #expect(await manager([e]).ensureAll())
    let again = manager([e])
    #expect(await again.ensureAll())
    #expect(again.hashCount == 0)
    #expect(server.requests.count == 1)
  }

  @Test func changedMtimeForcesRehashAndRepair() async throws {
    defer { cleanup() }
    let data = sampleData(60_000, seed: 15)
    let e = entry("a", path: "a.bin", data: data)
    server.set("/a", .body(data))
    #expect(await manager([e]).ensureAll())

    // Corrupt the file but keep its size: a new mtime invalidates the stamp, so it is hashed and replaced.
    var bad = data
    bad[10] ^= 0x55
    try bad.write(to: file(e))
    let m = manager([e])
    #expect(await m.ensureAll())
    #expect(m.hashCount >= 1)
    #expect(try Data(contentsOf: file(e)) == data)
    #expect(server.requests.count == 2)
  }

  @Test func wrongSizeFileIsReplacedWithoutHashing() async throws {
    defer { cleanup() }
    let data = sampleData(30_000, seed: 16)
    let e = entry("a", path: "a.bin", data: data)
    server.set("/a", .body(data))
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data("short".utf8).write(to: file(e))
    let m = manager([e])
    #expect(await m.ensureAll())
    #expect(try Data(contentsOf: file(e)) == data)
  }

  // MARK: resume

  @Test func resumesAPartFile() async throws {
    defer { cleanup() }
    let data = sampleData(200_000, seed: 17)
    let e = entry("a", path: "a.bin", data: data)
    server.set("/a", .body(data))
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try data.prefix(60_000).write(to: file(e).appendingPathExtension("part"))
    let m = manager([e])
    #expect(await m.ensureAll())
    #expect(try Data(contentsOf: file(e)) == data)
    #expect(server.requests.first?.range == "bytes=60000-")
    #expect(partFiles().isEmpty)
  }

  @Test func badResumedPartIsRetriedFromScratch() async throws {
    defer { cleanup() }
    let data = sampleData(150_000, seed: 18)
    let e = entry("a", path: "a.bin", data: data)
    server.set("/a", .body(data))
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try sampleData(50_000, seed: 99).write(to: file(e).appendingPathExtension("part"))  // garbage prefix
    let m = manager([e])
    #expect(await m.ensureAll())
    #expect(try Data(contentsOf: file(e)) == data)
    #expect(server.requests.count == 2)
    #expect(server.requests[0].range == "bytes=50000-" && server.requests[1].range == nil)
  }

  @Test func oversizedPartFileStartsOver() async throws {
    defer { cleanup() }
    let data = sampleData(40_000, seed: 19)
    let e = entry("a", path: "a.bin", data: data)
    server.set("/a", .body(data))
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try sampleData(90_000, seed: 20).write(to: file(e).appendingPathExtension("part"))
    #expect(await manager([e]).ensureAll())
    #expect(try Data(contentsOf: file(e)) == data)
    #expect(server.requests.first?.range == nil)
  }

  @Test func concurrentEnsureAllRunsOnce() async throws {
    defer { cleanup() }
    let data = sampleData(50_000, seed: 21)
    let e = entry("a", path: "a.bin", data: data)
    server.set("/a", .body(data))
    let m = manager([e])
    async let one = m.ensureAll()
    async let two = m.ensureAll()
    let results = await [one, two]
    #expect(results == [true, true])
    #expect(server.requests.count == 1)
  }

  @Test func contentRangeParsing() {
    #expect(FileDownloader.parseContentRange("bytes 100-199/200") == (100, 200))
    #expect(FileDownloader.parseContentRange("bytes 0-9/*") == (0, nil))
    #expect(FileDownloader.parseContentRange(nil) == (nil, nil))
    #expect(FileDownloader.parseContentRange("garbage") == (nil, nil))
  }
}
