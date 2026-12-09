import XCTest
@testable import JSICore

/// JustSayIt Cloud: the request the app sends to the Worker's POST /cloud/dictate, and how it reads the answer.
final class CloudDictateTests: XCTestCase {
  let ep = CloudDictateEndpoint(baseURL: "https://beta.example.dev/", licence: "payload.signature")
  func client() -> CloudClient { CloudClient(session: MockURLProtocol.session(), speechTimeout: 20, cleanupTimeout: 15) }
  func json(_ o: Any) -> Data { try! JSONSerialization.data(withJSONObject: o) }
  func text(_ d: Data) -> String { String(decoding: d, as: UTF8.self) }

  override func tearDown() { MockURLProtocol.reset(nil) }

  func testRequestIsMultipartWithLicenceModeLanguageVocabAndWav() throws {
    let wav = CloudWire.wav(from: [0, 0.25, -0.25])
    let r = try CloudWire.dictateRequest(endpoint: ep, wav: wav, mode: "written", language: "YUE", vocab: ["ChatDaddy", " Zorbex \n", "", "two\nlines"], timeout: 30, boundary: "B")
    XCTAssertEqual(r.url?.absoluteString, "https://beta.example.dev/cloud/dictate")
    XCTAssertEqual(r.httpMethod, "POST")
    XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer payload.signature")
    XCTAssertEqual(r.value(forHTTPHeaderField: "Content-Type"), "multipart/form-data; boundary=B")
    XCTAssertEqual(r.timeoutInterval, 30)
    let body = r.httpBody!
    let s = text(body)
    XCTAssertTrue(s.contains("name=\"mode\"\r\n\r\nwritten\r\n"))
    XCTAssertTrue(s.contains("name=\"language\"\r\n\r\nyue\r\n"), "Cantonese is sent as yue (the server passes it to Whisper), lower-cased")
    XCTAssertTrue(s.contains("name=\"vocab\"\r\n\r\nChatDaddy\nZorbex\ntwo lines\r\n"), "one word per line, blanks dropped, inner line breaks flattened")
    XCTAssertTrue(s.contains("name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n"))
    XCTAssertNotNil(body.range(of: wav), "the WAV bytes are in the body")
    XCTAssertTrue(s.hasSuffix("\r\n--B--\r\n"))
  }

  func testNoLanguageAndNoVocabSendNoFieldsAndAtMost150Words() throws {
    let r = try CloudWire.dictateRequest(endpoint: ep, wav: Data([0]), mode: "raw", language: nil, vocab: [], timeout: 30)
    let s = text(r.httpBody!)
    XCTAssertFalse(s.contains("name=\"language\"") || s.contains("name=\"vocab\""))
    let many = (0..<400).map { "w\($0)" }
    let big = try CloudWire.dictateRequest(endpoint: ep, wav: Data([0]), mode: "spoken", language: "", vocab: many, timeout: 30, boundary: "B")
    let vocabLine = text(big.httpBody!).components(separatedBy: "name=\"vocab\"\r\n\r\n")[1].components(separatedBy: "\r\n--B")[0]
    XCTAssertEqual(vocabLine.split(separator: "\n").count, 150)
    XCTAssertFalse(text(big.httpBody!).contains("name=\"language\""))
  }

  func testNeedsALicenceAndHttpsAndNeverPutsTheLicenceInTheUrl() throws {
    XCTAssertThrowsError(try CloudWire.dictateRequest(endpoint: CloudDictateEndpoint(baseURL: ep.baseURL, licence: "  "), wav: Data(), mode: "raw", language: nil, vocab: [], timeout: 5)) {
      XCTAssertEqual($0 as? CloudError, .noKey("JustSayIt Cloud"))
    }
    XCTAssertThrowsError(try CloudWire.dictateRequest(endpoint: CloudDictateEndpoint(baseURL: "http://example.com", licence: "x"), wav: Data(), mode: "raw", language: nil, vocab: [], timeout: 5))
    let r = try CloudWire.dictateRequest(endpoint: ep, wav: Data(), mode: "raw", language: nil, vocab: [], timeout: 5)
    XCTAssertFalse(r.url!.absoluteString.contains("payload"))
  }

  func testParsesTheWorkersAnswer() throws {
    let d = try CloudWire.parseDictation(json(["raw": " 你好 ", "text": "你好。", "lang": "yue", "ms": 812, "cleaned": true]))
    XCTAssertEqual(d, CloudDictation(raw: "你好", text: "你好。", lang: "yue", serverMs: 812, cleaned: true))
    let minimal = try CloudWire.parseDictation(json(["raw": "a", "text": "a"]))
    XCTAssertEqual(minimal.lang, "")
    XCTAssertFalse(minimal.cleaned)
    XCTAssertThrowsError(try CloudWire.parseDictation(Data("<html>login</html>".utf8)))
    XCTAssertThrowsError(try CloudWire.parseDictation(json(["text": "no raw"])))
  }

  func testDictateEndToEndWithAMockServer() async throws {
    MockURLProtocol.reset { _, _ in .init(status: 200, body: self.json(["raw": "um hi there", "text": "Hi there.", "lang": "en", "ms": 400, "cleaned": true])) }
    let d = try await client().dictate([Float](repeating: 0.1, count: 16000), endpoint: ep, mode: "spoken", language: nil, vocab: ["Anna"])
    XCTAssertEqual(d.text, "Hi there.")
    XCTAssertEqual(MockURLProtocol.seen.count, 1)
    XCTAssertEqual(MockURLProtocol.seen[0].0.value(forHTTPHeaderField: "Authorization"), "Bearer payload.signature")
  }

  func testServerErrorsShowTheServersOwnSentenceAndNeverTheLicence() async {
    let body = json(["error": "daily_limit", "message": "Today's JustSayIt Cloud allowance (4 hours) is used up. It resets at 00:00 UTC."])
    MockURLProtocol.reset { _, _ in .init(status: 429, body: body) }
    do { _ = try await client().dictate([0, 0], endpoint: ep, mode: "raw", language: nil, vocab: []); XCTFail() }
    catch {
      let e = error as? CloudError
      XCTAssertEqual(e, .http(status: 429, message: "Today's JustSayIt Cloud allowance (4 hours) is used up. It resets at 00:00 UTC."))
      XCTAssertFalse((e?.errorDescription ?? "").contains("payload.signature"))
    }
    // the existing shapes still read as before
    XCTAssertEqual(CloudWire.errorMessage(json(["error": "rate limited"]), redacting: nil), "rate limited")
    // a server that echoes the licence back has it cut out
    XCTAssertEqual(CloudWire.errorMessage(json(["error": "x", "message": "bad payload.signature here"]), redacting: "payload.signature"), "bad ••• here")
  }

  func testPlanWithDictateIsNotEmpty() {
    XCTAssertTrue(CloudPlan().isEmpty)
    XCTAssertFalse(CloudPlan(dictate: ep).isEmpty)
  }

  func testRefusesMoreThanFiveMinutesBeforeSendingAnything() async {
    MockURLProtocol.reset { _, _ in .init(status: 200, body: Data("{}".utf8)) }
    do { _ = try await client().dictate([Float](repeating: 0, count: 300 * 16000 + 1), endpoint: ep, mode: "raw", language: nil, vocab: []); XCTFail() }
    catch { XCTAssertTrue(error is CloudError) }
    XCTAssertTrue(MockURLProtocol.seen.isEmpty)
  }

  func testBuyUrlsForCloud() {
    XCTAssertEqual(LicenseService.buyCloudURL(yearly: true).absoluteString, "https://justsayit-beta.justsayit.workers.dev/buy/cloud?plan=yearly")
    XCTAssertEqual(LicenseService.buyCloudURL(yearly: false).absoluteString, "https://justsayit-beta.justsayit.workers.dev/buy/cloud?plan=monthly")
  }
}
