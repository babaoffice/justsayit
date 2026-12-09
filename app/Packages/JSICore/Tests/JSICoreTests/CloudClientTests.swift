import XCTest
@testable import JSICore

/// Answers every request of a test session from `handler`; `nil` handler result = never answer (for the timeout test).
final class MockURLProtocol: URLProtocol, @unchecked Sendable {
  struct Reply { var status: Int; var body: Data; var error: URLError? = nil }
  nonisolated(unsafe) static var handler: ((URLRequest, Data) -> Reply?)?
  nonisolated(unsafe) static var seen: [(URLRequest, Data)] = []

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    var body = request.httpBody ?? Data()
    if let s = request.httpBodyStream {
      s.open()
      var buf = [UInt8](repeating: 0, count: 65536)
      while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; body.append(buf, count: n) }
      s.close()
    }
    Self.seen.append((request, body))
    guard let reply = Self.handler?(request, body) else { return }   // hang
    if let e = reply.error { client?.urlProtocol(self, didFailWithError: e); return }
    let resp = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: nil)!
    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: reply.body)
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}

  static func session() -> URLSession {
    let c = URLSessionConfiguration.ephemeral
    c.protocolClasses = [MockURLProtocol.self]
    return URLSession(configuration: c)
  }
  static func reset(_ h: ((URLRequest, Data) -> Reply?)?) { handler = h; seen = [] }
}

final class CloudClientTests: XCTestCase {
  let endpoint = CloudEndpoint(baseURL: "https://api.example.com/v1/", apiKey: "sk-secret-123456", model: "whisper-1", label: "Example")
  func client(speech: TimeInterval = 20, cleanup: TimeInterval = 15) -> CloudClient {
    CloudClient(session: MockURLProtocol.session(), speechTimeout: speech, cleanupTimeout: cleanup)
  }
  func json(_ o: Any) -> Data { try! JSONSerialization.data(withJSONObject: o) }
  func latin1(_ d: Data) -> String { String(decoding: d, as: UTF8.self) }

  override func tearDown() { MockURLProtocol.reset(nil) }

  // MARK: WAV

  func testWavHeader() {
    let d = CloudWire.wav(from: [0, 0.5, -0.5, 1, -1, 2, .nan])
    XCTAssertEqual(d.count, 44 + 7 * 2)
    XCTAssertEqual(String(decoding: d[0..<4], as: UTF8.self), "RIFF")
    XCTAssertEqual(String(decoding: d[8..<12], as: UTF8.self), "WAVE")
    XCTAssertEqual(String(decoding: d[12..<16], as: UTF8.self), "fmt ")
    func u32(_ o: Int) -> Int { (0..<4).reduce(0) { $0 | Int(d[o + $1]) << (8 * $1) } }
    func u16(_ o: Int) -> Int { Int(d[o]) | Int(d[o + 1]) << 8 }
    XCTAssertEqual(u32(4), 36 + 14)       // RIFF size
    XCTAssertEqual(u32(16), 16)           // fmt chunk size
    XCTAssertEqual(u16(20), 1)            // PCM
    XCTAssertEqual(u16(22), 1)            // mono
    XCTAssertEqual(u32(24), 16000)        // sample rate
    XCTAssertEqual(u32(28), 32000)        // byte rate
    XCTAssertEqual(u16(32), 2)            // block align
    XCTAssertEqual(u16(34), 16)           // bits
    XCTAssertEqual(String(decoding: d[36..<40], as: UTF8.self), "data")
    XCTAssertEqual(u32(40), 14)
    func s16(_ i: Int) -> Int16 { Int16(bitPattern: UInt16(u16(44 + 2 * i))) }
    XCTAssertEqual(s16(0), 0)
    XCTAssertEqual(s16(1), 16384)
    XCTAssertEqual(s16(2), -16384)
    XCTAssertEqual(s16(3), 32767)
    XCTAssertEqual(s16(4), -32767)
    XCTAssertEqual(s16(5), 32767, "clipped, no wrap-around")
    XCTAssertEqual(s16(6), 0, "NaN becomes silence")
  }

  func testOneSecondOfSilenceSize() {
    // 1 s of silence: 44 + 32000 bytes
    XCTAssertEqual(CloudWire.wav(from: [Float](repeating: 0, count: 16000)).count, 32044)
  }

  // MARK: request builders

  func testSpeechRequestMultipart() throws {
    let wav = CloudWire.wav(from: [0.1, -0.1, 0.2])
    let req = try CloudWire.speechRequest(endpoint: endpoint, wav: wav, language: "yue", timeout: 20, boundary: "BOUND")
    XCTAssertEqual(req.url?.absoluteString, "https://api.example.com/v1/audio/transcriptions")
    XCTAssertEqual(req.httpMethod, "POST")
    XCTAssertEqual(req.timeoutInterval, 20)
    XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer sk-secret-123456")
    XCTAssertEqual(req.value(forHTTPHeaderField: "Content-Type"), "multipart/form-data; boundary=BOUND")
    let body = latin1(req.httpBody!)
    XCTAssertTrue(body.contains("name=\"model\"\r\n\r\nwhisper-1\r\n"))
    XCTAssertTrue(body.contains("name=\"language\"\r\n\r\nzh\r\n"), "Cantonese goes as zh")
    XCTAssertTrue(body.contains("name=\"response_format\"\r\n\r\njson\r\n"))
    XCTAssertTrue(body.contains("name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\nRIFF"))
    XCTAssertTrue(body.hasSuffix("\r\n--BOUND--\r\n"))
    XCTAssertNotNil(req.httpBody!.range(of: wav), "the WAV bytes are in the body")
  }

  func testSpeechRequestWithoutLanguageHasNoLanguageField() throws {
    let req = try CloudWire.speechRequest(endpoint: endpoint, wav: Data([1]), language: nil, timeout: 20)
    XCTAssertFalse(latin1(req.httpBody!).contains("name=\"language\""))
  }

  func testNoAuthorizationHeaderWithoutKey() throws {
    let e = CloudEndpoint(baseURL: "http://localhost:11434/v1", apiKey: nil, model: "qwen2.5:7b", requiresKey: false)
    let req = try CloudWire.chatRequest(endpoint: e, system: "s", user: "u", timeout: 15)
    XCTAssertNil(req.value(forHTTPHeaderField: "Authorization"))
  }

  func testChatRequestBody() throws {
    let p = try buildCleanupPrompt(mode: .spoken, lang: "en", vocab: ["ChatDaddy", "Claude"], text: "um hello there world")
    let req = try CloudWire.chatRequest(endpoint: endpoint, system: p.system, user: p.user, timeout: 15)
    XCTAssertEqual(req.url?.absoluteString, "https://api.example.com/v1/chat/completions")
    XCTAssertEqual(req.timeoutInterval, 15)
    let o = try JSONSerialization.jsonObject(with: req.httpBody!) as! [String: Any]
    XCTAssertEqual(o["model"] as? String, "whisper-1")
    XCTAssertEqual(o["temperature"] as? Double, 0.2)
    let msgs = o["messages"] as! [[String: String]]
    XCTAssertEqual(msgs.map { $0["role"] }, ["system", "user"])
    XCTAssertEqual(msgs[0]["content"], p.system)
    XCTAssertTrue(msgs[0]["content"]!.contains("ChatDaddy, Claude"), "the vocabulary is in the system prompt")
    XCTAssertEqual(msgs[1]["content"], "<<<um hello there world>>>")
  }

  func testBuilderErrors() {
    XCTAssertThrowsError(try CloudWire.chatRequest(endpoint: CloudEndpoint(baseURL: "https://x/v1", apiKey: " ", model: "m", label: "OpenAI"), system: "", user: "", timeout: 1)) {
      XCTAssertEqual($0 as? CloudError, .noKey("OpenAI"))
    }
    XCTAssertThrowsError(try CloudWire.chatRequest(endpoint: CloudEndpoint(baseURL: "", apiKey: "k", model: "m"), system: "", user: "", timeout: 1)) {
      XCTAssertEqual($0 as? CloudError, .badURL(""))
    }
    XCTAssertThrowsError(try CloudWire.chatRequest(endpoint: CloudEndpoint(baseURL: "ftp://x/v1", apiKey: "k", model: "m"), system: "", user: "", timeout: 1)) {
      XCTAssertEqual($0 as? CloudError, .badURL("ftp://x/v1"))
    }
    XCTAssertThrowsError(try CloudWire.chatRequest(endpoint: CloudEndpoint(baseURL: "https://x/v1", apiKey: "k", model: "", label: "Doubao"), system: "", user: "", timeout: 1)) {
      XCTAssertEqual($0 as? CloudError, .noModel("Doubao"))
    }
  }

  // MARK: through the client (URLProtocol mock)

  func testTranscribeParsesText() async throws {
    MockURLProtocol.reset { _, _ in .init(status: 200, body: self.json(["text": "  hello world \n"])) }
    let t = try await client().transcribe([0.1, 0.2], endpoint: endpoint, language: "en")
    XCTAssertEqual(t, "hello world")
    let (req, body) = MockURLProtocol.seen[0]
    XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer sk-secret-123456")
    XCTAssertTrue(latin1(body).contains("name=\"model\"\r\n\r\nwhisper-1"))
    XCTAssertTrue(latin1(body).contains("name=\"language\"\r\n\r\nen"))
  }

  func testChatParsesContent() async throws {
    MockURLProtocol.reset { _, _ in .init(status: 200, body: self.json(["choices": [["message": ["role": "assistant", "content": "Hello, world."]]]])) }
    let c = try await client().chat(system: "s", user: "u", endpoint: endpoint)
    XCTAssertEqual(c, "Hello, world.")
  }

  func testParsers() throws {
    XCTAssertEqual(try CloudWire.parseTranscript(json(["text": "  hi there \n"])), "hi there")
    XCTAssertEqual(try CloudWire.parseTranscript(json(["text": ""])), "")
    XCTAssertThrowsError(try CloudWire.parseTranscript(Data("<html>".utf8)))
    XCTAssertThrowsError(try CloudWire.parseTranscript(json(["nope": 1])))
    XCTAssertEqual(try CloudWire.parseChat(json(["choices": [["message": ["content": [["type": "text", "text": "a"], ["text": "b"]]]]]])), "ab")
    XCTAssertThrowsError(try CloudWire.parseChat(json(["choices": []])))
  }

  func testHTTPErrorKeepsProviderMessageAndHidesTheKey() async {
    MockURLProtocol.reset { _, _ in
      .init(status: 401, body: self.json(["error": ["message": "Incorrect API key provided: sk-secret-123456. Check it.", "type": "invalid_request_error"]]))
    }
    do {
      _ = try await client().transcribe([0], endpoint: endpoint, language: nil)
      XCTFail("should throw")
    } catch let e as CloudError {
      guard case .http(let status, let message) = e else { return XCTFail("\(e)") }
      XCTAssertEqual(status, 401)
      XCTAssertTrue(message.contains("Incorrect API key provided"))
      XCTAssertFalse(message.contains("sk-secret-123456"), "the key is cut out of provider messages")
      XCTAssertFalse((e.errorDescription ?? "").contains("sk-secret-123456"))
    } catch { XCTFail("\(error)") }
  }

  func testOtherErrorBodyShapes() {
    XCTAssertEqual(CloudWire.errorMessage(json(["error": "rate limited"]), redacting: nil), "rate limited")
    XCTAssertEqual(CloudWire.errorMessage(json(["message": "bad model"]), redacting: nil), "bad model")
    XCTAssertEqual(CloudWire.errorMessage(Data("oops".utf8), redacting: nil), "oops")
    XCTAssertEqual(CloudWire.errorMessage(Data("<html>502</html>".utf8), redacting: nil), "")
  }

  func testMissingKeyDoesNotSendAnything() async {
    MockURLProtocol.reset { _, _ in .init(status: 200, body: Data("{}".utf8)) }
    var e = endpoint; e.apiKey = nil; e.label = "OpenAI"
    do { _ = try await client().chat(system: "s", user: "u", endpoint: e); XCTFail() }
    catch { XCTAssertEqual(error as? CloudError, .noKey("OpenAI")) }
    XCTAssertTrue(MockURLProtocol.seen.isEmpty)
  }

  func testTimeout() async {
    MockURLProtocol.reset { _, _ in nil }   // never answers
    let t0 = Date()
    do { _ = try await client(speech: 0.3).transcribe([0], endpoint: endpoint, language: nil); XCTFail() }
    catch { XCTAssertEqual(error as? CloudError, .timeout) }
    XCTAssertLessThan(Date().timeIntervalSince(t0), 5)
    MockURLProtocol.reset { _, _ in nil }
    do { _ = try await client(cleanup: 0.3).chat(system: "s", user: "u", endpoint: endpoint); XCTFail() }
    catch { XCTAssertEqual(error as? CloudError, .timeout) }
  }

  func testURLErrorsMap() async {
    MockURLProtocol.reset { _, _ in .init(status: 0, body: Data(), error: URLError(.timedOut)) }
    do { _ = try await client().chat(system: "s", user: "u", endpoint: endpoint); XCTFail() }
    catch { XCTAssertEqual(error as? CloudError, .timeout) }
    MockURLProtocol.reset { _, _ in .init(status: 0, body: Data(), error: URLError(.notConnectedToInternet)) }
    do { _ = try await client().chat(system: "s", user: "u", endpoint: endpoint); XCTFail() }
    catch { XCTAssertEqual(error as? CloudError, .network("no internet")) }
  }

  func testBadReply() async {
    MockURLProtocol.reset { _, _ in .init(status: 200, body: self.json(["unexpected": true])) }
    do { _ = try await client().chat(system: "s", user: "u", endpoint: endpoint); XCTFail() }
    catch { guard case .badResponse = error as? CloudError else { return XCTFail("\(error)") } }
  }

  // MARK: test connection

  func testConnectionLines() async {
    MockURLProtocol.reset { req, _ in
      if req.url!.path.hasSuffix("/audio/transcriptions") { return .init(status: 200, body: self.json(["text": ""])) }
      return .init(status: 200, body: self.json(["choices": [["message": ["content": "OK"]]]]))
    }
    let c = client()
    let s = await c.testSpeech(endpoint: endpoint)
    guard case .success(let sl) = s else { return XCTFail("\(s)") }
    XCTAssertTrue(sl.hasPrefix("Speech works (") && sl.hasSuffix(" ms)"), sl)
    // one second of silence: 44 + 32000 bytes of WAV in the body
    XCTAssertGreaterThan(MockURLProtocol.seen[0].1.count, 32044)
    let t = await c.testCleanup(endpoint: endpoint)
    guard case .success(let tl) = t else { return XCTFail("\(t)") }
    XCTAssertTrue(tl.hasPrefix("Cleanup works ("), tl)
    XCTAssertTrue(latin1(MockURLProtocol.seen[1].1).contains("Say OK"))

    MockURLProtocol.reset { _, _ in .init(status: 403, body: self.json(["error": ["message": "no access"]])) }
    let f = await c.testCleanup(endpoint: endpoint)
    guard case .failure(let e) = f else { return XCTFail() }
    XCTAssertEqual(e, .http(status: 403, message: "no access"))
    XCTAssertEqual(e.localizedDescription, "HTTP 403: no access")
  }

  // MARK: fallback

  func testCloudErrorFallsBackToLocal() async throws {
    MockURLProtocol.reset { _, _ in .init(status: 500, body: self.json(["error": ["message": "overloaded"]])) }
    var local = 0
    var note = ""
    let text: String
    switch try await cloudAttempt({ try await client().transcribe([0.1], endpoint: endpoint, language: nil) }) {
    case .success(let t): text = t
    case .failed(let why):
      note = CloudStatus.fallbackLine(.speech, why)
      local += 1
      text = "from this Mac"
    }
    XCTAssertEqual(local, 1)
    XCTAssertEqual(text, "from this Mac")
    XCTAssertEqual(note, "Cloud failed: HTTP 500: overloaded. Used this Mac.")
  }

  func testCloudSuccessSkipsLocal() async throws {
    MockURLProtocol.reset { _, _ in .init(status: 200, body: self.json(["text": "cloud text"])) }
    var local = 0
    switch try await cloudAttempt({ try await client().transcribe([0.1], endpoint: endpoint, language: nil) }) {
    case .success(let t): XCTAssertEqual(t, "cloud text")
    case .failed: local += 1
    }
    XCTAssertEqual(local, 0)
  }

  func testCancellationIsNotAFallback() async {
    do {
      _ = try await cloudAttempt { () async throws -> String in throw CancellationError() }
      XCTFail("Esc must cancel the dictation, not run it again locally")
    } catch { XCTAssertTrue(error is CancellationError) }
  }

  func testFallbackLines() {
    XCTAssertEqual(CloudStatus.fallbackLine(.speech, CloudError.timeout), "Cloud failed: timed out. Used this Mac.")
    XCTAssertEqual(CloudStatus.fallbackLine(.cleanup, CloudError.noKey("Groq"), usedLocal: false), "Cloud cleanup failed: no API key for Groq. Pasted without cleanup.")
  }

  // MARK: language

  func testLanguageHelpers() {
    XCTAssertEqual(CloudWire.asrLanguage("yue"), "zh")
    XCTAssertEqual(CloudWire.asrLanguage("EN"), "en")
    XCTAssertNil(CloudWire.asrLanguage(nil))
    XCTAssertNil(CloudWire.asrLanguage(""))
    XCTAssertEqual(CloudWire.guessLanguage(of: "Hello, this is a test."), "en")
    XCTAssertEqual(CloudWire.guessLanguage(of: "今日天氣好好，我哋出去玩"), "yue")
    XCTAssertEqual(CloudWire.guessLanguage(of: "今天天气很好，我们出去玩"), "zh")
    XCTAssertEqual(CloudWire.guessLanguage(of: "こんにちは、元気ですか"), "ja")
    XCTAssertEqual(CloudWire.guessLanguage(of: "안녕하세요 반갑습니다"), "ko")
    XCTAssertEqual(CloudWire.guessLanguage(of: "Bonjour, ça va très bien"), "")
    XCTAssertEqual(CloudWire.guessLanguage(of: ""), "")
  }

  // MARK: URL rules

  func testHttpOnlyForLocalHosts() throws {
    let allowed = ["http://localhost:11434/v1", "http://127.0.0.1:8000/v1", "http://127.5.5.5/v1", "http://10.1.2.3/v1",
                   "http://172.16.0.1/v1", "http://172.31.255.255/v1", "http://192.168.1.5:8000/v1", "http://169.254.10.10/v1",
                   "http://[::1]:8000/v1", "http://[fd12:3456::1]/v1", "http://[fe80::1]/v1", "http://[::ffff:192.168.1.5]/v1",
                   "http://mac-mini.local:8000/v1", "http://nas/v1", "http://nas:8000/v1", "http://app.localhost/v1",
                   "HTTP://LOCALHOST/v1", "http://2130706433/v1"]
    for u in allowed { XCTAssertNoThrow(try CloudWire.url(base: u, path: "chat/completions"), u) }
    let denied = ["http://api.openai.com/v1", "http://example.com/v1", "http://8.8.8.8/v1", "http://172.15.0.1/v1", "http://172.32.0.1/v1",
                  "http://192.169.1.1/v1", "http://169.255.1.1/v1", "http://11.0.0.1/v1", "http://[2001:db8::1]/v1",
                  "http://[fec0::1]/v1", "http://[::ffff:8.8.8.8]/v1", "http://134744072/v1", "http://localhost.evil.com/v1",
                  "http://10.0.0.1.evil.com/v1", "http://server.locally/v1"]
    for u in denied {
      XCTAssertThrowsError(try CloudWire.url(base: u, path: "chat/completions"), u) { e in
        XCTAssertEqual(e as? CloudError, .unsafeURL("Use https for internet servers"), u)
      }
    }
    // https is fine everywhere
    XCTAssertNoThrow(try CloudWire.url(base: "https://api.openai.com/v1/", path: "audio/transcriptions"))
    XCTAssertNoThrow(try CloudWire.url(base: "https://8.8.8.8/v1", path: "x"))
    XCTAssertEqual((CloudError.unsafeURL("Use https for internet servers")).errorDescription, "Use https for internet servers")
  }

  func testUserInfoRejected() {
    for u in ["https://user:pass@api.example.com/v1", "https://user@api.example.com/v1", "http://localhost:11434@evil.com/v1",
              "http://admin:x@localhost:8000/v1"] {
      XCTAssertThrowsError(try CloudWire.url(base: u, path: "chat/completions"), u) { e in
        guard case .unsafeURL = e as? CloudError else { return XCTFail("\(u): \(e)") }
      }
    }
    // an @ later in the address is not user info
    XCTAssertNoThrow(try CloudWire.url(base: "https://api.example.com/v1/@me", path: "x"))
  }

  func testOtherBadAddresses() {
    for u in ["", "   ", "ftp://example.com/v1", "api.example.com/v1", "https://", "file:///etc/passwd"] {
      XCTAssertThrowsError(try CloudWire.url(base: u, path: "x"), u) { e in
        guard case .badURL = e as? CloudError else { return XCTFail("\(u): \(e)") }
      }
    }
  }

  func testUnsafeURLNeverSendsAnything() async {
    MockURLProtocol.reset { _, _ in .init(status: 200, body: Data("{}".utf8)) }
    var e = endpoint; e.baseURL = "http://api.example.com/v1"
    do { _ = try await client().transcribe([0.1], endpoint: e, language: nil); XCTFail() }
    catch { XCTAssertEqual(error as? CloudError, .unsafeURL("Use https for internet servers")) }
    XCTAssertTrue(MockURLProtocol.seen.isEmpty)
  }

  // MARK: redirects

  func testRedirectGuardRule() {
    func ok(_ a: String, _ b: String) -> Bool { RedirectGuard.allows(from: URL(string: a), to: URL(string: b)) }
    XCTAssertTrue(ok("https://api.example.com/v1/x", "https://API.example.com/v2/y"))
    XCTAssertTrue(ok("https://api.example.com/v1/x", "https://api.example.com:443/v2/y"))
    XCTAssertTrue(ok("http://localhost/x", "http://localhost:80/y"))
    XCTAssertFalse(ok("https://api.example.com/x", "https://evil.example.net/x"))
    XCTAssertFalse(ok("https://api.example.com/x", "https://api2.example.com/x"))
    XCTAssertFalse(ok("https://api.example.com/x", "http://api.example.com/x"))
    XCTAssertFalse(ok("http://localhost/x", "https://localhost/x"))
    XCTAssertFalse(ok("https://api.example.com/x", "https://api.example.com:8443/x"))
    XCTAssertFalse(RedirectGuard.allows(from: URL(string: "https://a.com"), to: nil))
  }

  func testRedirectToAnotherHostIsRefused() async throws {
    let server = try TestHTTPServer(); defer { server.stop() }
    server.set("/v1/chat/completions", .redirect("http://localhost:\(server.port)/v1/stolen"))
    server.set("/v1/stolen", .body(json(["choices": [["message": ["content": "leaked"]]]])))
    let e = CloudEndpoint(baseURL: "\(server.base)/v1", apiKey: "sk-secret-123456", model: "m", label: "Mine")
    do { _ = try await CloudClient().chat(system: "s", user: "u", endpoint: e); XCTFail("a redirect to another host must fail") }
    catch let err as CloudError {
      guard case .network(let m) = err else { return XCTFail("\(err)") }
      XCTAssertTrue(m.contains("redirect"), m)
    }
    XCTAssertEqual(server.requests.map(\.path), ["/v1/chat/completions"], "the other host was never asked")
  }

  func testRedirectToAnotherSchemeIsRefused() async throws {
    let server = try TestHTTPServer(); defer { server.stop() }
    server.set("/v1/audio/transcriptions", .redirect("https://127.0.0.1:\(server.port)/v1/audio/transcriptions"))
    let e = CloudEndpoint(baseURL: "\(server.base)/v1", apiKey: "k", model: "m", requiresKey: false)
    do { _ = try await CloudClient().transcribe([0.1], endpoint: e, language: nil); XCTFail() }
    catch let err as CloudError { guard case .network = err else { return XCTFail("\(err)") } }
    XCTAssertEqual(server.requests.count, 1)
  }

  func testRedirectOnTheSameHostIsFollowed() async throws {
    let server = try TestHTTPServer(); defer { server.stop() }
    server.set("/v1/chat/completions", .redirect("/v1/moved"))
    server.set("/v1/moved", .body(json(["choices": [["message": ["content": "fine"]]]])))
    let e = CloudEndpoint(baseURL: "\(server.base)/v1", apiKey: "k", model: "m", requiresKey: false)
    let text = try await CloudClient().chat(system: "s", user: "u", endpoint: e)
    XCTAssertEqual(text, "fine")
  }

  // MARK: empty transcripts

  func testEmptyCloudTranscriptOfRealSpeechIsAFailure() {
    XCTAssertTrue(CloudWire.isEmptyCloudFailure(cleaned: "", speechSeconds: 2.0))
    XCTAssertTrue(CloudWire.isEmptyCloudFailure(cleaned: " \n", speechSeconds: 0.51))
    XCTAssertFalse(CloudWire.isEmptyCloudFailure(cleaned: "", speechSeconds: 0.5), "half a second or less may really be a cough")
    XCTAssertFalse(CloudWire.isEmptyCloudFailure(cleaned: "", speechSeconds: 0.2))
    XCTAssertFalse(CloudWire.isEmptyCloudFailure(cleaned: "hello", speechSeconds: 3))
    // the line the user sees
    let line = CloudStatus.fallbackLine(.speech, CloudError.badResponse("empty transcript"))
    XCTAssertEqual(line, "Cloud failed: unexpected reply (empty transcript). Used this Mac.")
  }

  // MARK: non-JSON replies

  func testNonJSONSpeechReplyIsAFailure() async {
    // a captive portal answers 200 with a login page; a proxy may answer 200 with plain text
    for body in ["<html><body>Please log in to the Wi-Fi</body></html>", "Welcome to the hotel network", "[1,2,3]", ""] {
      MockURLProtocol.reset { _, _ in .init(status: 200, body: Data(body.utf8)) }
      do { _ = try await client().transcribe([0.1], endpoint: endpoint, language: nil); XCTFail("accepted: \(body)") }
      catch { guard case .badResponse = error as? CloudError else { return XCTFail("\(error)") } }
    }
    MockURLProtocol.reset { _, _ in .init(status: 200, body: self.json(["text": "real transcript"])) }
    let t = try? await client().transcribe([0.1], endpoint: endpoint, language: nil)
    XCTAssertEqual(t, "real transcript")
  }
}
