import CryptoKit
import XCTest
@testable import JSICore

final class LicenseTests: XCTestCase {
  // The fixture is signed by the Worker's JS code (beta/cf/src/license.js) with a throwaway test key, so this proves the
  // two languages agree on the format.
  struct FixturePayload: Decodable { var id: String; var email: String; var entitlements: [String]; var issued: Int; var expires: Int
                                     var customer: String; var subscription: String; var checkout: String }
  struct Fixture: Decodable { var testPublicKey: String; var licence: String; var payload: FixturePayload }

  func assertMatchesFixture(_ p: LicensePayload, file: StaticString = #filePath, line: UInt = #line) {
    let f = Self.fixture.payload
    XCTAssertEqual([p.id, p.email, p.customer, p.subscription, p.checkout], [f.id, f.email, f.customer, f.subscription, f.checkout], file: file, line: line)
    XCTAssertEqual(p.entitlements, f.entitlements, file: file, line: line)
    XCTAssertEqual([p.v, p.issued, p.expires], [1, f.issued, f.expires], file: file, line: line)
  }

  static let fixture: Fixture = {
    // .../app/Packages/JSICore/Tests/JSICoreTests/LicenseTests.swift -> repo root is five levels up from the folder.
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let url = dir.appendingPathComponent("../../../../../beta/cf/test/fixtures/licence-fixture.json").standardized
    return try! JSONDecoder().decode(Fixture.self, from: try! Data(contentsOf: url))
  }()

  var testKey: Curve25519.Signing.PublicKey { try! .init(rawRepresentation: Data(base64Encoded: Self.fixture.testPublicKey)!) }

  /// Signs like the Worker does (key order and all), with a key made here.
  func make(_ key: Curve25519.Signing.PrivateKey, json: String) -> String {
    let bytes = Data(json.utf8)
    return License.base64URLEncode(bytes) + "." + License.base64URLEncode(try! key.signature(for: bytes))
  }

  func testGoodLicenceFromJavaScriptVerifies() throws {
    let p = try License.verify(Self.fixture.licence, publicKey: testKey).get()
    assertMatchesFixture(p)
    XCTAssertEqual(p.id, "lic_0123456789ab")
    XCTAssertEqual(p.entitlements, ["byok"])
    XCTAssertEqual(p.subscription, "sub_TEST0123456789")
    XCTAssertEqual(p.customer, "cus_TEST0123456789")
    XCTAssertTrue(p.has("byok"))
    XCTAssertFalse(p.has("cloud"))
  }

  func testPastedWhitespaceAndLinkAreAccepted() throws {
    let l = Self.fixture.licence
    let wrapped = String(l.prefix(100)) + "\n  " + String(l.dropFirst(100)) + "  \n"
    assertMatchesFixture(try License.verify(wrapped, publicKey: testKey).get())
    assertMatchesFixture(try License.verify("justsayit://license?key=\(l)", publicKey: testKey).get())
  }

  func testTamperedPayloadIsRejected() {
    let parts = Self.fixture.licence.split(separator: ".").map(String.init)
    var obj = try! JSONSerialization.jsonObject(with: License.base64URLDecode(parts[0])!) as! [String: Any]
    obj["entitlements"] = ["byok", "cloud"]
    let evil = License.base64URLEncode(try! JSONSerialization.data(withJSONObject: obj))
    XCTAssertEqual(License.verify("\(evil).\(parts[1])", publicKey: testKey), .failure(.badSignature))
    // A flipped signature byte too.
    var sig = License.base64URLDecode(parts[1])!
    sig[0] ^= 1
    XCTAssertEqual(License.verify("\(parts[0]).\(License.base64URLEncode(sig))", publicKey: testKey), .failure(.badSignature))
  }

  func testWrongKeyIsRejected() {
    let other = Curve25519.Signing.PrivateKey().publicKey
    XCTAssertEqual(License.verify(Self.fixture.licence, publicKey: other), .failure(.badSignature))
    // The app's embedded key is not the test key either.
    XCTAssertEqual(License.verify(Self.fixture.licence), .failure(.badSignature))
  }

  func testGarbageIsRejected() {
    for g in ["", "   ", "abc", "a.b", "a.b.c", "....", "%%%.%%%", "eyJ2IjoxfQ.", ".AAAA", "eyJ2IjoxfQ.AAAA", String(repeating: "A", count: 5000),
              "justsayit://license?key=", "justsayit://license", "héllo.wörld"] {
      if case .success = License.verify(g, publicKey: testKey) { XCTFail("accepted \(g.prefix(20))") }
    }
  }

  func testSignedButNotALicenceAndUnknownVersion() {
    let key = Curve25519.Signing.PrivateKey()
    XCTAssertEqual(License.verify(make(key, json: "[1,2]"), publicKey: key.publicKey), .failure(.malformed))
    XCTAssertEqual(License.verify(make(key, json: #"{"v":2,"id":"x","entitlements":[],"issued":1}"#), publicKey: key.publicKey), .failure(.unsupportedVersion))
    // Unknown fields are ignored.
    let p = try? License.verify(make(key, json: #"{"v":1,"id":"x","entitlements":["byok","future"],"issued":1,"newField":true}"#), publicKey: key.publicKey).get()
    XCTAssertEqual(p?.entitlements, ["byok", "future"])
  }

  func testExpiryAndGrace() {
    let end = 1_800_000_000
    let p = LicensePayload(id: "x", entitlements: ["byok"], issued: 1, expires: end + License.graceSeconds)
    XCTAssertEqual(License.graceSeconds, 14 * 86_400)
    XCTAssertEqual(p.paidUntil, Date(timeIntervalSince1970: Double(end)))
    XCTAssertTrue(p.grants("byok", now: Date(timeIntervalSince1970: Double(end))), "inside the grace days: still unlocked")
    XCTAssertTrue(p.grants("byok", now: Date(timeIntervalSince1970: Double(end + License.graceSeconds - 1))))
    XCTAssertFalse(p.grants("byok", now: Date(timeIntervalSince1970: Double(end + License.graceSeconds))), "past expires: locked")
    XCTAssertFalse(p.grants("cloud", now: Date(timeIntervalSince1970: 0)), "an entitlement it does not have")
    let forever = LicensePayload(id: "x", entitlements: ["byok"], issued: 1)
    XCTAssertTrue(forever.grants("byok", now: Date(timeIntervalSince1970: 9_000_000_000)), "no expires = never")
  }

  func testEmbeddedPublicKeyMatchesTheCommittedFile() throws {
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let file = dir.appendingPathComponent("../../../../tools/license-public-key.txt").standardized
    let text = try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    XCTAssertEqual(text, LicenseKey.publicKeyBase64)
    XCTAssertEqual(Data(base64Encoded: text)?.count, 32)
    _ = LicenseKey.publicKey   // parses
  }

  func testKeyFromURL() {
    XCTAssertEqual(License.key(fromURL: URL(string: "justsayit://license?key=abc.def")!), "abc.def")
    XCTAssertEqual(License.key(fromURL: URL(string: "JustSayIt://License?key=abc.def&x=1")!), "abc.def")
    XCTAssertNil(License.key(fromURL: URL(string: "justsayit://other?key=abc")!))
    XCTAssertNil(License.key(fromURL: URL(string: "https://license?key=abc")!))
    XCTAssertNil(License.key(fromURL: URL(string: "justsayit://license")!))
    XCTAssertNil(License.key(fromURL: URL(string: "justsayit://license?key=")!))
  }

  // MARK: renewing

  func testRefreshSchedule() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    func p(expiresIn s: Double?, sub: String? = "sub_1") -> LicensePayload {
      LicensePayload(id: "x", entitlements: ["byok"], issued: 1, expires: s.map { Int(now.timeIntervalSince1970 + $0) }, subscription: sub)
    }
    let day = 86_400.0
    XCTAssertFalse(LicenseService.shouldRefresh(p(expiresIn: 200 * day), lastAttempt: nil, now: now), "far from the end: no call")
    XCTAssertFalse(LicenseService.shouldRefresh(p(expiresIn: 31 * day), lastAttempt: nil, now: now))
    XCTAssertTrue(LicenseService.shouldRefresh(p(expiresIn: 29 * day), lastAttempt: nil, now: now))
    XCTAssertTrue(LicenseService.shouldRefresh(p(expiresIn: -3 * day), lastAttempt: nil, now: now), "expired: keep trying, a renewal may have happened")
    XCTAssertFalse(LicenseService.shouldRefresh(p(expiresIn: 5 * day), lastAttempt: now.addingTimeInterval(-3600), now: now), "tried an hour ago")
    XCTAssertTrue(LicenseService.shouldRefresh(p(expiresIn: 5 * day), lastAttempt: now.addingTimeInterval(-21 * 3600), now: now))
    XCTAssertFalse(LicenseService.shouldRefresh(p(expiresIn: nil), lastAttempt: nil, now: now), "never expires: never calls")
    XCTAssertFalse(LicenseService.shouldRefresh(p(expiresIn: 5 * day, sub: nil), lastAttempt: nil, now: now), "no subscription: nothing to renew")
  }

  func testAcceptRefresh() throws {
    let key = Curve25519.Signing.PrivateKey()
    let other = Curve25519.Signing.PrivateKey()
    func lic(_ k: Curve25519.Signing.PrivateKey, id: String = "lic_a", sub: String = "sub_1", expires: Int) -> String {
      make(k, json: #"{"v":1,"id":"\#(id)","entitlements":["byok"],"issued":1,"expires":\#(expires),"customer":"cus_1","subscription":"\#(sub)"}"#)
    }
    let current = LicensePayload(id: "lic_a", entitlements: ["byok"], issued: 1, expires: 1000, customer: "cus_1", subscription: "sub_1")
    func body(_ l: String) -> Data { try! JSONSerialization.data(withJSONObject: ["licence": l]) }
    let good = LicenseService.acceptRefresh(responseBody: body(lic(key, expires: 2000)), current: current, publicKey: key.publicKey)
    XCTAssertEqual(good?.payload.expires, 2000)
    XCTAssertNil(LicenseService.acceptRefresh(responseBody: body(lic(key, expires: 1000)), current: current, publicKey: key.publicKey), "not longer")
    XCTAssertNil(LicenseService.acceptRefresh(responseBody: body(lic(key, expires: 500)), current: current, publicKey: key.publicKey), "shorter")
    XCTAssertNil(LicenseService.acceptRefresh(responseBody: body(lic(other, expires: 2000)), current: current, publicKey: key.publicKey), "wrong signer")
    XCTAssertNil(LicenseService.acceptRefresh(responseBody: body(lic(key, id: "lic_b", expires: 2000)), current: current, publicKey: key.publicKey), "someone else's licence")
    XCTAssertNil(LicenseService.acceptRefresh(responseBody: body(lic(key, sub: "sub_2", expires: 2000)), current: current, publicKey: key.publicKey))
    XCTAssertNil(LicenseService.acceptRefresh(responseBody: Data("not json".utf8), current: current, publicKey: key.publicKey))
    XCTAssertNil(LicenseService.acceptRefresh(responseBody: Data(#"{"error":"canceled"}"#.utf8), current: current, publicKey: key.publicKey))
  }

  func testPortalURL() {
    let u = LicenseService.portalURL(licence: " ab.cd \n")
    XCTAssertEqual(u?.absoluteString, "https://justsayit-beta.justsayit.workers.dev/billing/portal?licence=ab.cd")
    XCTAssertEqual(LicenseService.buyURL.path, "/buy/byok")
  }
}
