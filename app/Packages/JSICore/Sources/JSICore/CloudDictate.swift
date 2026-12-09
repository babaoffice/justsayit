import Foundation

// JustSayIt Cloud: our own server recognises the speech and tidies it up, for people whose licence includes "cloud"
// (Worker route POST /cloud/dictate, beta/cf/src/cloud.js). One request does both steps, so there is no separate tidy-up
// call. The licence is the only credential; it is sent in the Authorization header and never logged. Audio and text are
// never logged here either. Same safety rules as the other cloud calls: https only, no redirect to another host.

/// Where JustSayIt Cloud lives and who is asking.
public struct CloudDictateEndpoint: Sendable, Equatable {
  /// The licence Worker, e.g. `https://justsayit-beta.justsayit.workers.dev` (`LicenseService.baseURL`).
  public var baseURL: String
  /// The licence text (a signed licence whose entitlements include "cloud"). Not a secret, but not logged.
  public var licence: String
  public var label: String

  public init(baseURL: String = LicenseService.baseURL, licence: String, label: String = "JustSayIt Cloud") {
    self.baseURL = baseURL; self.licence = licence; self.label = label
  }
}

/// The Worker's answer: `{raw, text, lang, ms, cleaned}`.
public struct CloudDictation: Sendable, Equatable {
  /// The recognised text, before tidy-up.
  public var raw: String
  /// The tidied text (equal to `raw` for mode "raw", very short text, or when the server's cleanup failed).
  public var text: String
  /// ISO code such as "yue", "zh", "en"; empty when the server could not tell.
  public var lang: String
  /// Server time for the whole request.
  public var serverMs: Int
  /// True when `text` really went through the cleanup model.
  public var cleaned: Bool

  public init(raw: String, text: String, lang: String, serverMs: Int, cleaned: Bool) {
    self.raw = raw; self.text = text; self.lang = lang; self.serverMs = serverMs; self.cleaned = cleaned
  }
}

extension CloudWire {
  /// A limit the server enforces: at most this much audio per request (5 minutes of 16 kHz mono 16-bit = 9.6 MB).
  public static let dictateMaxSeconds = 300
  /// The server takes at most 150 vocabulary words.
  public static let dictateMaxVocab = 150

  /// `POST {base}/cloud/dictate`, multipart: file (WAV), mode, optional language and vocab (one word per line).
  /// `language` goes as typed ("yue" stays "yue": this server passes it to Whisper, which knows Cantonese).
  public static func dictateRequest(endpoint: CloudDictateEndpoint, wav: Data, mode: String, language: String?, vocab: [String],
                                    timeout: TimeInterval, boundary: String = "JSI-" + UUID().uuidString) throws -> URLRequest {
    let key = endpoint.licence.trimmingCharacters(in: .whitespacesAndNewlines)
    if key.isEmpty { throw CloudError.noKey(endpoint.label) }
    var req = URLRequest(url: try url(base: endpoint.baseURL, path: "cloud/dictate"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
    req.httpMethod = "POST"
    req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
    var body = Data()
    func field(_ name: String, _ value: String) {
      body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
    }
    field("mode", mode)
    if let l = language?.trimmingCharacters(in: .whitespaces).lowercased(), !l.isEmpty { field("language", l) }
    // One word or phrase per line; a line break inside a word would split it, so those become spaces.
    let words = vocab.prefix(dictateMaxVocab).map { $0.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    if !words.isEmpty { field("vocab", words.joined(separator: "\n")) }
    body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
    body.append(wav)
    body.append(Data("\r\n--\(boundary)--\r\n".utf8))
    req.httpBody = body
    return req
  }

  /// `{raw, text, lang, ms, cleaned}`. Anything else with a 200 (a captive portal page) is a failure, not a transcript.
  public static func parseDictation(_ data: Data) throws -> CloudDictation {
    guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw CloudError.badResponse("not JSON") }
    guard let raw = o["raw"] as? String, let text = o["text"] as? String else { throw CloudError.badResponse("no text") }
    return CloudDictation(raw: raw.trimmingCharacters(in: .whitespacesAndNewlines), text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                          lang: (o["lang"] as? String) ?? "", serverMs: (o["ms"] as? Int) ?? 0, cleaned: (o["cleaned"] as? Bool) ?? (raw != text))
  }
}

extension CloudClient {
  /// 30 s: one request holds speech recognition and tidy-up.
  public static let dictateTimeout: TimeInterval = 30

  /// Recognition + tidy-up on JustSayIt Cloud. `samples` are 16 kHz mono; `mode` is "raw", "spoken" or "written".
  public func dictate(_ samples: [Float], endpoint: CloudDictateEndpoint, mode: String, language: String?, vocab: [String]) async throws -> CloudDictation {
    guard samples.count <= CloudWire.dictateMaxSeconds * 16000 else { throw CloudError.network("recording too long for JustSayIt Cloud (5 minutes)") }
    let req = try CloudWire.dictateRequest(endpoint: endpoint, wav: CloudWire.wav(from: samples), mode: mode, language: language, vocab: vocab, timeout: Self.dictateTimeout)
    let data = try await send(req, timeout: Self.dictateTimeout, key: endpoint.licence)
    return try CloudWire.parseDictation(data)
  }

}
