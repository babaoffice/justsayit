import Foundation

// Optional cloud recognition and cleanup through the OpenAI-compatible API shape (`/audio/transcriptions`,
// `/chat/completions`). URLSession only. Everything here is pure or takes the session as a parameter, so tests can
// run it against a URLProtocol mock. The key is only ever put in the Authorization header: it is never logged, and it
// is cut out of any error text a provider sends back. Audio is never logged either.

/// One place to send requests to: base URL (e.g. `https://api.openai.com/v1`), key and model name.
public struct CloudEndpoint: Sendable, Equatable {
  public var baseURL: String
  public var apiKey: String?
  public var model: String
  /// Providers that need a key (OpenAI, Groq, ...) fail with `.noKey` before anything is sent; Ollama and custom
  /// servers set this to false and send the header only when a key exists.
  public var requiresKey: Bool
  /// Shown in error lines, e.g. "OpenAI". Never the URL or the key.
  public var label: String

  public init(baseURL: String, apiKey: String?, model: String, requiresKey: Bool = true, label: String = "Cloud") {
    self.baseURL = baseURL; self.apiKey = apiKey; self.model = model; self.requiresKey = requiresKey; self.label = label
  }
}

/// Why a cloud call failed. `errorDescription` is one short phrase for the overlay.
public enum CloudError: Error, LocalizedError, Equatable, Sendable {
  case noKey(String)               // provider label
  case badURL(String)              // what was typed (a URL never holds the key)
  case noModel(String)             // provider label
  case http(status: Int, message: String)
  case timeout
  case network(String)
  case badResponse(String)
  /// The address is refused for safety (plain http to an internet server, or a user name / password in the URL).
  /// The text is a short sentence for the user.
  case unsafeURL(String)

  public var errorDescription: String? {
    switch self {
    case .noKey(let p): return "no API key for \(p)"
    case .badURL(let u): return u.isEmpty ? "no server address set" : "bad address \"\(u.prefix(60))\""
    case .noModel(let p): return "no model name set for \(p)"
    case .http(let s, let m): return m.isEmpty ? "HTTP \(s)" : "HTTP \(s): \(m)"
    case .timeout: return "timed out"
    case .network(let m): return m
    case .badResponse(let m): return "unexpected reply (\(m))"
    case .unsafeURL(let m): return m
    }
  }
}

/// The text of the "used this Mac" line.
public enum CloudStatus {
  public enum Stage: String, Sendable { case speech, cleanup }

  /// e.g. "Cloud failed: timed out. Used this Mac."
  public static func fallbackLine(_ stage: Stage, _ error: Error, usedLocal: Bool = true) -> String {
    let why = short((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
    let what = stage == .speech ? "Cloud failed" : "Cloud cleanup failed"
    return usedLocal ? "\(what): \(why). Used this Mac." : "\(what): \(why). Pasted without cleanup."
  }

  static func short(_ text: String) -> String {
    let one = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return one.count > 90 ? String(one.prefix(90)) + "…" : one
  }
}

/// Result of one cloud attempt: the value, or why it failed (for the fallback).
public enum CloudAttempt<T: Sendable>: Sendable {
  case success(T)
  case failed(Error)
}

/// Runs `operation`; any error becomes `.failed` so the caller can use the local pipeline instead. Cancellation (the user
/// pressed Esc) is not a failure: it is rethrown.
public func cloudAttempt<T: Sendable>(_ operation: () async throws -> T) async throws -> CloudAttempt<T> {
  do { return .success(try await operation()) }
  catch is CancellationError { throw CancellationError() }
  catch { return .failed(error) }
}

/// Pure pieces: WAV encoding, request builders, response parsers.
public enum CloudWire {
  /// 16 kHz mono Float32 samples as a 16-bit PCM WAV file (every OpenAI-compatible server reads this).
  public static func wav(from samples: [Float], sampleRate: Int = 16000) -> Data {
    let dataBytes = samples.count * 2
    var d = Data(capacity: 44 + dataBytes)
    func u32(_ v: Int) { var x = UInt32(truncatingIfNeeded: v).littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
    func u16(_ v: Int) { var x = UInt16(truncatingIfNeeded: v).littleEndian; withUnsafeBytes(of: &x) { d.append(contentsOf: $0) } }
    d.append(contentsOf: Array("RIFF".utf8)); u32(36 + dataBytes)
    d.append(contentsOf: Array("WAVE".utf8))
    d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(sampleRate); u32(sampleRate * 2); u16(2); u16(16)
    d.append(contentsOf: Array("data".utf8)); u32(dataBytes)
    var pcm = [Int16](repeating: 0, count: samples.count)
    for (i, s) in samples.enumerated() {
      let c = max(-1, min(1, s.isFinite ? s : 0))
      pcm[i] = Int16((c * 32767).rounded()).littleEndian
    }
    pcm.withUnsafeBytes { d.append(contentsOf: $0) }
    return d
  }

  /// `{base}/{path}`, with the base trimmed of spaces and trailing slashes. https with a host; plain http only for this
  /// Mac, the home network and local names (`isLocalHost`). No user name / password in the address.
  public static func url(base: String, path: String) throws -> URL {
    let typed = base.trimmingCharacters(in: .whitespacesAndNewlines)
    var b = typed
    while b.hasSuffix("/") { b.removeLast() }
    guard let comps = URLComponents(string: b), let scheme = comps.scheme?.lowercased(), ["http", "https"].contains(scheme),
          let host = comps.host, !host.isEmpty, let u = URL(string: b + "/" + path) else { throw CloudError.badURL(typed) }
    if comps.user != nil || comps.password != nil {
      throw CloudError.unsafeURL("Remove the user name and password from the address")
    }
    if scheme == "http" && !isLocalHost(host) { throw CloudError.unsafeURL("Use https for internet servers") }
    return u
  }

  /// True for hosts where plain http is acceptable: loopback, private IPv4 (10/8, 172.16/12, 192.168/16, 169.254/16),
  /// IPv6 loopback / unique-local (fc00::/7) / link-local (fe80::/10), `localhost`, `.local` names and names without a dot.
  /// Number-only hosts such as `2130706433` are read the way the system reads them (as an IPv4 address).
  public static func isLocalHost(_ rawHost: String) -> Bool {
    var host = rawHost.lowercased()
    if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
    if let pct = host.firstIndex(of: "%") { host = String(host[..<pct]) }   // IPv6 zone id
    while host.hasSuffix(".") { host.removeLast() }
    if host.isEmpty { return false }
    var v4 = in_addr()
    if inet_aton(host, &v4) != 0 { return isPrivateIPv4(UInt32(bigEndian: v4.s_addr)) }
    var v6 = in6_addr()
    if inet_pton(AF_INET6, host, &v6) == 1 {
      let b = withUnsafeBytes(of: &v6) { Array($0) }
      if b[0..<15].allSatisfy({ $0 == 0 }) && b[15] == 1 { return true }                 // ::1
      if b[0] & 0xFE == 0xFC { return true }                                              // fc00::/7
      if b[0] == 0xFE && b[1] & 0xC0 == 0x80 { return true }                              // fe80::/10
      if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xFF && b[11] == 0xFF {            // ::ffff:a.b.c.d
        return isPrivateIPv4(UInt32(b[12]) << 24 | UInt32(b[13]) << 16 | UInt32(b[14]) << 8 | UInt32(b[15]))
      }
      return false
    }
    if host.contains(":") { return false }   // some other IPv6 form we could not read
    if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") { return true }
    return !host.contains(".")
  }

  private static func isPrivateIPv4(_ a: UInt32) -> Bool {
    let b0 = a >> 24, b1 = (a >> 16) & 0xFF
    return b0 == 127 || b0 == 10 || (b0 == 172 && (16...31).contains(b1)) || (b0 == 192 && b1 == 168) || (b0 == 169 && b1 == 254)
  }

  /// Speech longer than this that comes back empty from the cloud (after cleaning) is a failed call, not silence.
  public static let emptyTranscriptMinSpeechSeconds = 0.5

  /// The cloud transcript is empty after cleaning although `speechSeconds` of speech were sent: treat it as a cloud failure
  /// so this Mac recognises it instead (otherwise the dictation would be lost without a word).
  public static func isEmptyCloudFailure(cleaned: String, speechSeconds: Double) -> Bool {
    cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && speechSeconds > emptyTranscriptMinSpeechSeconds
  }

  /// The language the speech API gets: an ISO code, or nil. Cantonese goes as "zh": the API takes ISO 639-1 codes, and
  /// "yue" is rejected by some providers.
  public static func asrLanguage(_ code: String?) -> String? {
    guard let c = code?.lowercased(), !c.isEmpty else { return nil }
    return c == "yue" ? "zh" : c
  }

  /// A guess at the language of a transcript when the speech API did not say (`response_format=json` has no language).
  /// Japanese kana -> ja, Hangul -> ko, Han -> yue when it reads Cantonese else zh, plain ASCII letters -> en, else "".
  public static func guessLanguage(of text: String) -> String {
    var han = 0, kana = 0, hangul = 0, ascii = 0, other = 0
    for s in text.unicodeScalars {
      switch s.value {
      case 0x3040...0x30FF: kana += 1
      case 0xAC00...0xD7AF, 0x1100...0x11FF: hangul += 1
      case 0x4E00...0x9FFF, 0x3400...0x4DBF: han += 1
      case 0x41...0x5A, 0x61...0x7A: ascii += 1
      default: if s.properties.isAlphabetic { other += 1 }
      }
    }
    if kana > 0 { return "ja" }
    if hangul > 0 && hangul >= han { return "ko" }
    if han > 0 && han * 3 >= ascii { return looksCantonese(text) ? "yue" : "zh" }
    if ascii > 0 && other == 0 { return "en" }
    return ""
  }

  // MARK: requests

  public static func speechRequest(endpoint: CloudEndpoint, wav: Data, language: String?, timeout: TimeInterval,
                                   boundary: String = "JSI-" + UUID().uuidString) throws -> URLRequest {
    var req = try baseRequest(endpoint, path: "audio/transcriptions", timeout: timeout)
    req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
    var body = Data()
    func field(_ name: String, _ value: String) {
      body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
    }
    field("model", endpoint.model)
    if let l = asrLanguage(language) { field("language", l) }
    field("response_format", "json")
    body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
    body.append(wav)
    body.append(Data("\r\n--\(boundary)--\r\n".utf8))
    req.httpBody = body
    return req
  }

  public static func chatRequest(endpoint: CloudEndpoint, system: String, user: String, temperature: Double = 0.2,
                                 timeout: TimeInterval) throws -> URLRequest {
    var req = try baseRequest(endpoint, path: "chat/completions", timeout: timeout)
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    let payload: [String: Any] = [
      "model": endpoint.model,
      "temperature": temperature,
      "messages": [["role": "system", "content": system], ["role": "user", "content": user]],
    ]
    req.httpBody = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes])
    return req
  }

  private static func baseRequest(_ e: CloudEndpoint, path: String, timeout: TimeInterval) throws -> URLRequest {
    let key = e.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if e.requiresKey && key.isEmpty { throw CloudError.noKey(e.label) }
    if e.model.trimmingCharacters(in: .whitespaces).isEmpty { throw CloudError.noModel(e.label) }
    var req = URLRequest(url: try url(base: e.baseURL, path: path), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
    req.httpMethod = "POST"
    if !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
    return req
  }

  // MARK: responses

  /// `text` from `{"text": "..."}`. The request asks for JSON, so anything else with a 200 status (a captive portal's
  /// HTML page, a proxy's text) is a failure, not a transcript.
  public static func parseTranscript(_ data: Data) throws -> String {
    guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CloudError.badResponse("not JSON") }
    guard let t = o["text"] as? String else { throw CloudError.badResponse("no text") }
    return t.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// `choices[0].message.content` (a string, or a list of `{text}` parts).
  public static func parseChat(_ data: Data) throws -> String {
    guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let choices = o["choices"] as? [[String: Any]], let msg = choices.first?["message"] as? [String: Any] else {
      throw CloudError.badResponse("no choices")
    }
    if let s = msg["content"] as? String { return s }
    if let parts = msg["content"] as? [[String: Any]] { return parts.compactMap { $0["text"] as? String }.joined() }
    throw CloudError.badResponse("no content")
  }

  /// The provider's own message from an error body (`{"error":{"message":..}}`, `{"error":".."}`, `{"message":..}`), with the
  /// key cut out, or the first characters of the body.
  public static func errorMessage(_ data: Data, redacting key: String?) -> String {
    var msg = ""
    if let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
      if let e = o["error"] as? [String: Any], let m = e["message"] as? String { msg = m }
      else if o["error"] is String, let m = o["message"] as? String { msg = m }   // JustSayIt's own server: {"error": code, "message": sentence}
      else if let e = o["error"] as? String { msg = e }
      else if let m = o["message"] as? String { msg = m }
      else if let d = o["detail"] as? String { msg = d }
    } else if let s = String(data: data.prefix(300), encoding: .utf8), !s.hasPrefix("<") { msg = s }
    if let k = key?.trimmingCharacters(in: .whitespacesAndNewlines), k.count >= 4 {
      msg = msg.replacingOccurrences(of: k, with: "•••")
    }
    return CloudStatus.short(msg)
  }
}

/// Sends the requests. 20 s for speech, 15 s for cleanup (hard limits, not idle timeouts).
public struct CloudClient: Sendable {
  public var session: URLSession
  public var speechTimeout: TimeInterval
  public var cleanupTimeout: TimeInterval

  /// One ephemeral session for every cloud call (no cookies, no cache on disk). Its delegate refuses a redirect to another
  /// host, port or scheme, so the key and the audio cannot be passed on by a server that answers with a 3xx.
  public static let secureSession: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.httpCookieStorage = nil
    c.httpShouldSetCookies = false
    c.urlCache = nil
    c.requestCachePolicy = .reloadIgnoringLocalCacheData
    return URLSession(configuration: c, delegate: RedirectGuard(), delegateQueue: nil)
  }()

  public init(session: URLSession = CloudClient.secureSession, speechTimeout: TimeInterval = 20, cleanupTimeout: TimeInterval = 15) {
    self.session = session; self.speechTimeout = speechTimeout; self.cleanupTimeout = cleanupTimeout
  }

  /// Speech to text: the WAV of `samples` (16 kHz mono) to `{base}/audio/transcriptions`.
  public func transcribe(_ samples: [Float], endpoint: CloudEndpoint, language: String?) async throws -> String {
    let req = try CloudWire.speechRequest(endpoint: endpoint, wav: CloudWire.wav(from: samples), language: language, timeout: speechTimeout)
    let data = try await send(req, timeout: speechTimeout, key: endpoint.apiKey)
    return try CloudWire.parseTranscript(data)
  }

  /// Cleanup: one chat completion, temperature 0.2. Returns the reply text as is (the caller strips and checks it).
  public func chat(system: String, user: String, endpoint: CloudEndpoint) async throws -> String {
    let req = try CloudWire.chatRequest(endpoint: endpoint, system: system, user: user, timeout: cleanupTimeout)
    let data = try await send(req, timeout: cleanupTimeout, key: endpoint.apiKey)
    return try CloudWire.parseChat(data)
  }

  /// "Test connection" for speech: one second of silence. Success line: "Speech works (412 ms)".
  public func testSpeech(endpoint: CloudEndpoint) async -> Result<String, CloudError> {
    let t0 = DispatchTime.now()
    do {
      _ = try await transcribe([Float](repeating: 0, count: 16000), endpoint: endpoint, language: nil)
      return .success("Speech works (\(Self.ms(since: t0)) ms)")
    } catch { return .failure(Self.asCloudError(error)) }
  }

  /// "Test connection" for cleanup: "Say OK". Success line: "Cleanup works (530 ms)".
  public func testCleanup(endpoint: CloudEndpoint) async -> Result<String, CloudError> {
    let t0 = DispatchTime.now()
    do {
      _ = try await chat(system: "You are a connection test. Reply with one word.", user: "Say OK", endpoint: endpoint)
      return .success("Cleanup works (\(Self.ms(since: t0)) ms)")
    } catch { return .failure(Self.asCloudError(error)) }
  }

  private static func ms(since t: DispatchTime) -> Int { Int((DispatchTime.now().uptimeNanoseconds - t.uptimeNanoseconds) / 1_000_000) }
  static func asCloudError(_ e: Error) -> CloudError { (e as? CloudError) ?? .network(CloudStatus.short(e.localizedDescription)) }

  /// One request with a hard deadline; maps failures to `CloudError`. Returns the body of a 2xx reply.
  func send(_ req: URLRequest, timeout: TimeInterval, key: String?) async throws -> Data {
    let session = self.session
    let result: (Data, URLResponse)
    do {
      result = try await withThrowingTaskGroup(of: (Data, URLResponse).self) { group in
        group.addTask { try await session.data(for: req) }
        group.addTask {
          try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
          throw CloudError.timeout
        }
        defer { group.cancelAll() }
        return try await group.next()!
      }
    } catch let e as CloudError { throw e }
    catch is CancellationError { throw CancellationError() }
    catch let e as URLError {
      switch e.code {
      case .timedOut: throw CloudError.timeout
      case .cancelled: throw CancellationError()
      case .notConnectedToInternet: throw CloudError.network("no internet")
      case .cannotFindHost, .cannotConnectToHost: throw CloudError.network("cannot reach the server")
      default: throw CloudError.network(CloudStatus.short(e.localizedDescription))
      }
    }
    guard let http = result.1 as? HTTPURLResponse else { throw CloudError.badResponse("no HTTP reply") }
    if (300..<400).contains(http.statusCode) {   // only reached when `RedirectGuard` refused the redirect
      throw CloudError.network("the server redirected to another address (refused)")
    }
    guard (200..<300).contains(http.statusCode) else {
      throw CloudError.http(status: http.statusCode, message: CloudWire.errorMessage(result.0, redacting: key))
    }
    return result.0
  }
}

/// Lets a redirect through only when it stays on the same scheme, host and port (compared case-insensitively, default ports
/// filled in). Anything else is refused: the 3xx reply comes back as the response and `CloudClient` reports it.
final class RedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  static func allows(from: URL?, to: URL?) -> Bool {
    guard let a = from, let b = to, let sa = a.scheme?.lowercased(), let sb = b.scheme?.lowercased(), sa == sb,
          let ha = a.host?.lowercased(), let hb = b.host?.lowercased(), ha == hb else { return false }
    func port(_ u: URL, _ scheme: String) -> Int { u.port ?? (scheme == "https" ? 443 : 80) }
    return port(a, sa) == port(b, sb)
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(Self.allows(from: response.url ?? task.originalRequest?.url, to: request.url) ? request : nil)
  }
}

/// What a dictation may send to the cloud: nil = that step stays on this Mac.
public struct CloudPlan: Sendable {
  public var speech: CloudEndpoint?
  public var cleanup: CloudEndpoint?
  public var client: CloudClient
  /// JustSayIt Cloud: our server does recognition and tidy-up in one request (then `speech` and `cleanup` are nil).
  public var dictate: CloudDictateEndpoint?
  public init(speech: CloudEndpoint? = nil, cleanup: CloudEndpoint? = nil, client: CloudClient = CloudClient(), dictate: CloudDictateEndpoint? = nil) {
    self.speech = speech; self.cleanup = cleanup; self.client = client; self.dictate = dictate
  }
  public var isEmpty: Bool { speech == nil && cleanup == nil && dictate == nil }
}
