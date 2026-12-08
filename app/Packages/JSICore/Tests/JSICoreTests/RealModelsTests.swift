import Foundation
import Testing
@testable import JSICore

/// Opt-in check against the real models folder on this Mac (hashes about 3.3 GB once).
/// Run with: JSI_REAL_MODELS=1 swift test --filter RealModelsTests
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["JSI_REAL_MODELS"] == "1"))
struct RealModelsTests {
  @Test func bundledManifestVerifiesInstalledFilesThenUsesStamps() async throws {
    let manifest = try ModelManifest.bundled()
    let t0 = Date()
    let first = ModelManager(manifest: manifest)
    #expect(await first.ensureAll())
    let firstSeconds = Date().timeIntervalSince(t0)
    #expect(first.status == .ready)

    let t1 = Date()
    let second = ModelManager(manifest: manifest)
    #expect(await second.ensureAll())
    let secondSeconds = Date().timeIntervalSince(t1)
    print("REAL first: \(first.status) hashed=\(first.hashCount) \(String(format: "%.2f", firstSeconds))s; "
          + "second: \(second.status) hashed=\(second.hashCount) \(String(format: "%.3f", secondSeconds))s")
    #expect(second.hashCount == 0)
    #expect(secondSeconds < 1)
  }
}
