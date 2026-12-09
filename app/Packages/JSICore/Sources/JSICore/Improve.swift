import Foundation

// The JustSayIt Improvement Program (Mac side): an invite-only, opt-in programme where a person agrees to send their
// dictation recordings and text to the JustSayIt team, to improve accuracy. Default OFF; leaving deletes the data on the
// server. Everything here is pure or takes its session / store as a parameter, so the self-checks run it against a
// URLProtocol mock and temporary files (never the real server, Keychain or support folder).
//
// Server contract (base URL `LicenseService.baseURL`):
//   POST   /improve/join    {code, device, appVersion}                        -> 200 {participant, token} | 403 | 429
//   POST   /improve/upload  Bearer; multipart `meta` (JSON) + optional `audio` -> 200 | 401 | 410 | 413 | 429
//                           the same id again updates the stored item (a later correction); an update leaves out
//                           rawText / engine / appVersion and the server keeps the stored ones
//   DELETE /improve/item?id=<uuid>   Bearer                                    -> 200
//   GET    /improve/status  Bearer                                             -> {joined, items, since}
//   POST   /improve/leave   Bearer                                             -> {ok, deleted}
// The token is only ever put in the Authorization header: it is never logged and never part of an error text.

// MARK: - what is sent

/// The JSON of the `meta` part of an upload. The keys are the server contract.
public struct ImproveMeta: Codable, Equatable, Sendable {
  public var id: String
  /// ISO 8601, e.g. `2026-12-09T10:15:00Z`.
  public var date: String
  public var lang: String
  public var mode: String
  /// The recognised text before tidy-up (the same as `finalText` when there was no tidy-up or it is not known).
  public var rawText: String
  public var finalText: String
  /// `local`, `byok` or `cloud`: the plan the dictation ran on.
  public var engine: String
  public var appVersion: String
  public var speechSeconds: Double
  /// The History note, when the user wrote one.
  public var note: String?
  /// What it really said, from the note (at most `maxCorrectChars` characters).
  public var correctText: String?
  /// The language it really was (`yue`, `zh`, `en`, `mixed`), from the note.
  public var correctLang: String?
  /// One of `ImproveMistake`'s raw values, from the note.
  public var mistake: String?
  /// An update of an item the server already has: `rawText`, `engine` and `appVersion` are left out of the JSON (the server
  /// keeps the stored ones). Not part of the JSON itself.
  public var update = false

  public static let maxCorrectChars = 20_000

  private enum CodingKeys: String, CodingKey {
    case id, date, lang, mode, rawText, finalText, engine, appVersion, speechSeconds, note, correctText, correctLang, mistake
  }

  public init(id: String, date: String, lang: String, mode: String, rawText: String, finalText: String, engine: String,
              appVersion: String, speechSeconds: Double, note: String? = nil,
              correctText: String? = nil, correctLang: String? = nil, mistake: String? = nil, update: Bool = false) {
    self.id = id; self.date = date; self.lang = lang; self.mode = mode; self.rawText = rawText; self.finalText = finalText
    self.engine = engine; self.appVersion = appVersion; self.speechSeconds = speechSeconds; self.note = note
    self.correctText = correctText; self.correctLang = correctLang; self.mistake = mistake; self.update = update
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(id, forKey: .id)
    try c.encode(date, forKey: .date)
    try c.encode(lang, forKey: .lang)
    try c.encode(mode, forKey: .mode)
    if !update {
      try c.encode(rawText, forKey: .rawText)
      try c.encode(engine, forKey: .engine)
      try c.encode(appVersion, forKey: .appVersion)
    }
    try c.encode(finalText, forKey: .finalText)
    try c.encode(speechSeconds, forKey: .speechSeconds)
    try c.encodeIfPresent(note, forKey: .note)
    try c.encodeIfPresent(correctText, forKey: .correctText)
    try c.encodeIfPresent(correctLang, forKey: .correctLang)
    try c.encodeIfPresent(mistake, forKey: .mistake)
  }
}

/// The mistake tags a History note can carry; the raw values are the server contract.
public enum ImproveMistake: String, CaseIterable, Sendable {
  case wrongWord = "wrong_word", missedWord = "missed_word", extraWord = "extra_word", punctuation, language, ok, other

  /// Very few words, for the chips.
  public var label: String {
    switch self {
    case .wrongWord: return "Wrong word"
    case .missedWord: return "Missed word"
    case .extraWord: return "Extra word"
    case .punctuation: return "Punctuation"
    case .language: return "Language"
    case .ok: return "All good"
    case .other: return "Other"
    }
  }
}

public enum ImproveEngine: String, Sendable { case local, byok, cloud }

public struct ImproveCredentials: Equatable, Sendable {
  public var participant: String
  public var token: String
  public init(participant: String, token: String) { self.participant = participant; self.token = token }
}

/// Where the participant id and the token live (the Keychain in the app, a fake in the checks).
/// `load` may block (a Keychain read): never call it on the main thread.
public protocol ImproveCredentialStore: Sendable {
  func load() -> ImproveCredentials?
  /// False when it could not be saved.
  func save(_ c: ImproveCredentials) -> Bool
  /// False when it could not be removed (a missing item counts as removed).
  func clear() -> Bool
}

// MARK: - the invite link

public enum ImproveLink {
  public static let maxCodeLength = 64

  /// `justsayit://improve` with or without `?code=`.
  public static func isImproveLink(_ url: URL) -> Bool {
    url.scheme?.lowercased() == "justsayit" && url.host?.lowercased() == "improve"
  }

  /// The invite code of `justsayit://improve?code=XXXX`, or nil when there is none (or it is not made of letters, digits, - and _).
  public static func code(from url: URL) -> String? {
    guard isImproveLink(url), let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
          let raw = items.first(where: { $0.name == "code" })?.value else { return nil }
    return normalise(raw)
  }

  /// Trimmed; nil when empty, too long or holding anything but letters, digits, "-" and "_". The case is kept.
  public static func normalise(_ raw: String) -> String? {
    let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty, t.utf8.count <= maxCodeLength else { return nil }
    let ok = t.unicodeScalars.allSatisfy { s in
      (48...57).contains(s.value) || (65...90).contains(s.value) || (97...122).contains(s.value) || s == "-" || s == "_"
    }
    return ok ? t : nil
  }
}

// MARK: - the saved queue

/// One dictation waiting to be sent. The text, language, mode and note are read from the History row when it is sent;
/// only what History does not keep (the text before tidy-up, the plan) lives here.
public struct ImproveEntry: Codable, Equatable, Sendable {
  public var id: String
  public var raw: String?
  public var engine: String
  public var enqueued: Date
  public var notBefore: Date
  public var tries: Int
  /// The server said the recording is too big, or it already has the recording: send the text only.
  public var textOnly: Bool
  /// The server already has this item and a note was added or changed: send the same id again (the server updates it).
  public var isUpdate: Bool
  /// Bumped when the note changes while this entry is waiting or being sent, so a change made during a send is not lost.
  public var revision: Int

  public init(id: String, raw: String? = nil, engine: String, enqueued: Date, notBefore: Date, tries: Int = 0, textOnly: Bool = false,
              isUpdate: Bool = false, revision: Int = 0) {
    self.id = id; self.raw = raw; self.engine = engine; self.enqueued = enqueued; self.notBefore = notBefore
    self.tries = tries; self.textOnly = textOnly; self.isUpdate = isUpdate; self.revision = revision
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    raw = try c.decodeIfPresent(String.self, forKey: .raw)
    engine = try c.decodeIfPresent(String.self, forKey: .engine) ?? "local"
    enqueued = try c.decodeIfPresent(Date.self, forKey: .enqueued) ?? Date()
    notBefore = try c.decodeIfPresent(Date.self, forKey: .notBefore) ?? Date()
    tries = try c.decodeIfPresent(Int.self, forKey: .tries) ?? 0
    textOnly = try c.decodeIfPresent(Bool.self, forKey: .textOnly) ?? false
    isUpdate = try c.decodeIfPresent(Bool.self, forKey: .isUpdate) ?? false
    revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 0
  }
}

/// A server copy to remove ("Remove from Improvement Program", or the History row was deleted).
public struct ImproveDelete: Codable, Equatable, Sendable {
  public var id: String
  public var notBefore: Date
  public var tries: Int
  public init(id: String, notBefore: Date, tries: Int = 0) { self.id = id; self.notBefore = notBefore; self.tries = tries }
}

public struct ImproveState: Codable, Equatable, Sendable {
  public static let maxSentIds = 5000
  public var version = 1
  public var pending: [ImproveEntry] = []
  public var deletes: [ImproveDelete] = []
  /// Ids already on the server (the most recent `maxSentIds`), for the "Shared" mark and for deleting.
  public var sent: [String] = []
  /// How many were sent since joining.
  public var sentCount = 0
  /// The ids (most recent `maxSentIds`) whose recording is on the server: a later note edit is then sent as text only.
  public var audioSent: [String] = []

  public init() {}

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
    pending = try c.decodeIfPresent([ImproveEntry].self, forKey: .pending) ?? []
    deletes = try c.decodeIfPresent([ImproveDelete].self, forKey: .deletes) ?? []
    sent = try c.decodeIfPresent([String].self, forKey: .sent) ?? []
    sentCount = try c.decodeIfPresent(Int.self, forKey: .sentCount) ?? 0
    audioSent = try c.decodeIfPresent([String].self, forKey: .audioSent) ?? []
  }

  /// The server has `id` now. `audio` is true when this upload carried the recording. `revision` is the entry's revision when
  /// the upload started: when the note changed during the send, the entry stays queued as an update.
  public mutating func markSent(_ id: String, audio: Bool = false, revision: Int? = nil) {
    if audio && !audioSent.contains(id) { audioSent.append(id) }
    if audioSent.count > Self.maxSentIds { audioSent.removeFirst(audioSent.count - Self.maxSentIds) }
    if let revision, let i = pending.firstIndex(where: { $0.id == id }), pending[i].revision != revision {
      pending[i].isUpdate = true
      pending[i].textOnly = pending[i].textOnly || audioSent.contains(id)
      pending[i].tries = 0
    } else {
      pending.removeAll { $0.id == id }
    }
    if !sent.contains(id) { sent.append(id); sentCount += 1 }
    if sent.count > Self.maxSentIds { sent.removeFirst(sent.count - Self.maxSentIds) }
  }
}

/// The queue and the list of sent ids, in a file of mode 0600 in the support folder (nil url = memory only: previews and checks).
/// Writes run on a background queue; `flush()` waits for them. Safe to use from any thread.
public final class ImproveStateStore: @unchecked Sendable {
  public static let maxFileBytes = 4 << 20

  public static var defaultURL: URL { JSIPaths.supportDirectory.appendingPathComponent("improve-queue.json") }

  private let url: URL?
  private let lock = NSLock()
  private var state = ImproveState()
  private var generation = 0
  private let queue = DispatchQueue(label: "JustSayIt.improve.store", qos: .utility)

  public init(url: URL?) {
    self.url = url
    if let url, let data = Self.read(url) {
      let dec = JSONDecoder()
      dec.dateDecodingStrategy = .iso8601
      if let s = try? dec.decode(ImproveState.self, from: data) { state = s }
    }
  }

  public var snapshot: ImproveState { lock.lock(); defer { lock.unlock() }; return state }

  /// Changes when the whole state is cleared (join, leave): a sender that started before ignores what it finds afterwards.
  public var epoch: Int { lock.lock(); defer { lock.unlock() }; return generation }

  @discardableResult
  public func mutate<T>(_ body: (inout ImproveState) -> T) -> T {
    lock.lock()
    let r = body(&state)
    let snap = state
    lock.unlock()
    write(snap)
    return r
  }

  /// Forgets everything (and deletes the file).
  public func reset() {
    lock.lock()
    state = ImproveState()
    generation += 1
    lock.unlock()
    write(ImproveState())
  }

  public func flush() { queue.sync {} }

  private func write(_ snap: ImproveState) {
    guard let url else { return }
    queue.async {
      if snap == ImproveState() { unlink(url.path); return }   // nothing to keep: no file
      let enc = JSONEncoder()
      enc.dateEncodingStrategy = .iso8601
      guard let data = try? enc.encode(snap) else { return }
      try? Self.writePrivate(data, to: url)
    }
  }

  private static func read(_ url: URL) -> Data? {
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var st = stat()
    guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, Int(st.st_size) <= maxFileBytes else { return nil }
    return FileHandle(fileDescriptor: fd, closeOnDealloc: false).readDataToEndOfFile()
  }

  /// Hidden temporary file (0600) then rename; the folder is made 0700 when it has to be created; excluded from backups.
  private static func writePrivate(_ data: Data, to file: URL) throws {
    let dir = file.deletingLastPathComponent()
    try JSIPaths.ensurePrivateDirectory(dir)
    let tmp = dir.appendingPathComponent(".\(file.lastPathComponent).\(String(UInt64.random(in: .min ... .max), radix: 16)).tmp")
    let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    var failure: Int32 = 0
    data.withUnsafeBytes { buf in
      var off = 0
      while off < buf.count {
        let n = Darwin.write(fd, buf.baseAddress!.advanced(by: off), buf.count - off)
        if n < 0 { if errno == EINTR { continue }; failure = errno; return }
        if n == 0 { failure = EIO; return }
        off += n
      }
    }
    close(fd)
    if failure == 0 {
      var u = tmp
      var v = URLResourceValues()
      v.isExcludedFromBackup = true
      try? u.setResourceValues(v)
      if rename(tmp.path, file.path) != 0 { failure = errno }
    }
    if failure != 0 {
      unlink(tmp.path)
      throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
    }
  }
}

// MARK: - the server

/// What the server answered, in the cases the app acts on.
public enum ImproveHTTP: Equatable, Sendable {
  case ok(Data)
  /// 403 on join: the invite code is not valid.
  case badCode
  /// 401: the token is not known.
  case unauthorized
  /// 410: this participant left, or was removed. Treat as left.
  case gone
  /// 413: too big.
  case tooLarge
  /// 429, with the `Retry-After` seconds when the server said.
  case rateLimited(TimeInterval?)
  /// Any other 4xx: the request itself is wrong, retrying will not help.
  case rejected(Int)
  /// 5xx and anything unexpected: try again later.
  case server(Int)
  /// No answer: offline, timed out, refused. A short phrase, never an address.
  case network(String)
  /// The base address is not https: nothing was sent.
  case insecure
}

public struct ImproveJoinReply: Equatable, Sendable {
  public var participant: String
  public var token: String
}

public struct ImproveServerStatus: Equatable, Sendable {
  public var joined: Bool
  public var items: Int
  public var since: String?
}

/// Pure pieces: request builders and reply parsers.
public enum ImproveWire {
  /// Resends and deletes wait at least 30 s, doubling per failed try, at most an hour.
  public static func backoff(tries: Int) -> TimeInterval { min(3600, 30 * pow(2, Double(min(max(tries, 0), 7)))) }

  public static func iso(_ d: Date) -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f.string(from: d)
  }

  public static func url(base: String, path: String, query: [URLQueryItem] = []) -> URL? {
    var b = base.trimmingCharacters(in: .whitespacesAndNewlines)
    while b.hasSuffix("/") { b.removeLast() }
    guard var c = URLComponents(string: b + path), c.scheme?.lowercased() == "https", let host = c.host, !host.isEmpty,
          c.user == nil, c.password == nil else { return nil }
    if !query.isEmpty { c.queryItems = query }
    return c.url
  }

  private static func request(_ url: URL, method: String, token: String?, timeout: TimeInterval = 60) -> URLRequest {
    var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
    r.httpMethod = method
    if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
    return r
  }

  public static func joinRequest(base: String, code: String, device: String, appVersion: String) -> URLRequest? {
    guard let u = url(base: base, path: "/improve/join") else { return nil }
    var r = request(u, method: "POST", token: nil)
    r.setValue("application/json", forHTTPHeaderField: "Content-Type")
    r.httpBody = try? JSONSerialization.data(withJSONObject: ["code": code, "device": device, "appVersion": appVersion], options: [.sortedKeys])
    return r
  }

  /// The upload: multipart with `meta` (JSON) and, when there is a recording, `audio` (m4a).
  public static func uploadRequest(base: String, token: String, meta: ImproveMeta, audio: Data?,
                                   boundary: String = "JSI-" + UUID().uuidString) -> URLRequest? {
    guard let u = url(base: base, path: "/improve/upload") else { return nil }
    let enc = JSONEncoder()
    enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    guard let json = try? enc.encode(meta) else { return nil }
    var r = request(u, method: "POST", token: token, timeout: 120)
    r.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
    var body = Data()
    body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"meta\"\r\nContent-Type: application/json\r\n\r\n".utf8))
    body.append(json)
    body.append(Data("\r\n".utf8))
    if let audio {
      body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"audio\"; filename=\"\(meta.id).m4a\"\r\nContent-Type: audio/mp4\r\n\r\n".utf8))
      body.append(audio)
      body.append(Data("\r\n".utf8))
    }
    body.append(Data("--\(boundary)--\r\n".utf8))
    r.httpBody = body
    return r
  }

  public static func deleteRequest(base: String, token: String, id: String) -> URLRequest? {
    guard let u = url(base: base, path: "/improve/item", query: [URLQueryItem(name: "id", value: id)]) else { return nil }
    return request(u, method: "DELETE", token: token)
  }

  public static func statusRequest(base: String, token: String) -> URLRequest? {
    url(base: base, path: "/improve/status").map { request($0, method: "GET", token: token) }
  }

  public static func leaveRequest(base: String, token: String) -> URLRequest? {
    url(base: base, path: "/improve/leave").map { request($0, method: "POST", token: token) }
  }

  public static func parseJoin(_ data: Data) -> ImproveJoinReply? {
    guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let p = o["participant"] as? String, let t = o["token"] as? String, !p.isEmpty, !t.isEmpty else { return nil }
    return ImproveJoinReply(participant: p, token: t)
  }

  public static func parseStatus(_ data: Data) -> ImproveServerStatus? {
    guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let joined = o["joined"] as? Bool else { return nil }
    let items = (o["items"] as? Int) ?? Int((o["items"] as? Double) ?? 0)
    return ImproveServerStatus(joined: joined, items: max(0, items), since: o["since"] as? String)
  }

  /// `{"ok":true,...}`: the leave went through. 200 without a readable body counts too (the status code is the answer).
  public static func leaveConfirmed(_ data: Data) -> Bool {
    guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let ok = o["ok"] as? Bool else { return true }
    return ok
  }

  public static func classify(status: Int, data: Data, retryAfter: String?) -> ImproveHTTP {
    switch status {
    case 200..<300: return .ok(data)
    case 401: return .unauthorized
    case 403: return .badCode
    case 410: return .gone
    case 413: return .tooLarge
    case 429:
      let secs = retryAfter.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }.map { min(3600, max(1, $0)) }
      return .rateLimited(secs)
    case 400..<500: return .rejected(status)
    default: return .server(status)
    }
  }
}

/// The HTTP calls. https only; every answer comes back as an `ImproveHTTP`, nothing throws.
public struct ImproveClient: Sendable {
  public var baseURL: String
  public var session: URLSession

  public init(baseURL: String = LicenseService.baseURL, session: URLSession = ImproveClient.makeSession()) {
    self.baseURL = baseURL
    self.session = session
  }

  /// No cookies, no cache, no saved credentials.
  public static func makeSession() -> URLSession {
    let c = URLSessionConfiguration.ephemeral
    c.timeoutIntervalForRequest = 60
    c.timeoutIntervalForResource = 300
    c.httpCookieStorage = nil
    c.urlCache = nil
    c.waitsForConnectivity = false
    return URLSession(configuration: c)
  }

  public func join(code: String, device: String, appVersion: String) async -> ImproveHTTP {
    await send(ImproveWire.joinRequest(base: baseURL, code: code, device: device, appVersion: appVersion))
  }

  public func upload(meta: ImproveMeta, audio: Data?, token: String) async -> ImproveHTTP {
    await send(ImproveWire.uploadRequest(base: baseURL, token: token, meta: meta, audio: audio))
  }

  public func deleteItem(id: String, token: String) async -> ImproveHTTP {
    await send(ImproveWire.deleteRequest(base: baseURL, token: token, id: id))
  }

  public func status(token: String) async -> ImproveHTTP {
    await send(ImproveWire.statusRequest(base: baseURL, token: token))
  }

  public func leave(token: String) async -> ImproveHTTP {
    await send(ImproveWire.leaveRequest(base: baseURL, token: token))
  }

  private func send(_ request: URLRequest?) async -> ImproveHTTP {
    guard let request else { return .insecure }
    do {
      let (data, response) = try await session.data(for: request)
      guard let http = response as? HTTPURLResponse else { return .server(0) }
      let result = ImproveWire.classify(status: http.statusCode, data: data, retryAfter: http.value(forHTTPHeaderField: "Retry-After"))
      switch result {   // what the server said, for the diagnostic log (the status only, never the body or the token)
      case .server(let s): DiagnosticsLog.shared.error(.improve, "improvement program request failed, HTTP \(s)", code: "http-\(s)")
      case .rejected(let s): DiagnosticsLog.shared.error(.improve, "improvement program request was rejected, HTTP \(s)", code: "http-\(s)")
      default: break
      }
      return result
    } catch {
      DiagnosticsLog.shared.warn(.improve, "improvement program server could not be reached", error: error)
      if (error as? URLError)?.code == .timedOut { return .network("timed out") }
      if (error as? URLError)?.code == .notConnectedToInternet { return .network("offline") }
      return .network("no answer")
    }
  }
}

// MARK: - the sender

/// What the app says about one queued dictation when it is time to send it.
public enum ImproveLoad: Sendable {
  /// Send this. `audio` is the saved recording (nil = text only).
  case upload(ImproveMeta, audio: URL?)
  /// The History row is gone (or empty): forget it.
  case skip
}

public enum ImproveOutcome: Equatable, Sendable {
  /// Nothing queued, or nothing may be sent now (paused, not joined).
  case idle
  /// Something is queued and not due yet, or a send failed: ask again at this time.
  case waiting(until: Date)
  /// The server says this participant left or was removed (410): clear the local state.
  case left
  /// The server does not know the token (401): stop until the user acts.
  case authProblem
}

/// Sends what is queued, one at a time, with retry and back-off. Never throws, never blocks the caller's thread.
public final class ImproveRunner: @unchecked Sendable {
  /// Recordings bigger than this go as text only.
  public static let maxAudioBytes = 20 << 20
  private let client: ImproveClient
  private let store: ImproveStateStore
  private let credentials: ImproveCredentialStore
  private let isJoined: @Sendable () -> Bool
  private let isUploading: @Sendable () -> Bool
  private let load: @Sendable (ImproveEntry) async -> ImproveLoad
  private let now: @Sendable () -> Date

  public init(client: ImproveClient, store: ImproveStateStore, credentials: ImproveCredentialStore,
              isJoined: @escaping @Sendable () -> Bool, isUploading: @escaping @Sendable () -> Bool, load: @escaping @Sendable (ImproveEntry) async -> ImproveLoad,
              now: @escaping @Sendable () -> Date = { Date() }) {
    self.client = client; self.store = store; self.credentials = credentials
    self.isJoined = isJoined; self.isUploading = isUploading; self.load = load; self.now = now
  }

  /// Sends everything that is due. Server copies to remove go first, and go even while paused (that is the user taking data back);
  /// uploads need `isUploading` (joined, not paused).
  public func runDue() async -> ImproveOutcome {
    let epoch = store.epoch
    guard isJoined(), let creds = credentials.load() else { return .idle }
    var steps = 0
    while steps < 500 {
      steps += 1
      guard isJoined(), store.epoch == epoch else { return .idle }
      let t = now()
      let snap = store.snapshot

      if let d = snap.deletes.first(where: { $0.notBefore <= t }) {
        let r = await client.deleteItem(id: d.id, token: creds.token)
        guard store.epoch == epoch else { return .idle }
        switch r {
        case .ok, .rejected:   // done, or the server has no such item (404): either way it is not there
          store.mutate { s in s.deletes.removeAll { $0.id == d.id } }
        case .gone: return .left
        case .unauthorized: return .authProblem
        case .rateLimited(let after): return pushAll(by: after ?? ImproveWire.backoff(tries: d.tries), from: t)
        case .server, .network, .insecure, .badCode, .tooLarge:
          let until = t.addingTimeInterval(ImproveWire.backoff(tries: d.tries))
          store.mutate { s in if let i = s.deletes.firstIndex(where: { $0.id == d.id }) { s.deletes[i].tries += 1; s.deletes[i].notBefore = until } }
          return .waiting(until: until)
        }
        continue
      }

      guard isUploading(), let entry = snap.pending.first(where: { $0.notBefore <= t }) else { break }
      switch await load(entry) {
      case .skip:
        guard store.epoch == epoch else { return .idle }
        store.mutate { s in s.pending.removeAll { $0.id == entry.id } }
      case .upload(let meta, let audioURL):
        guard store.epoch == epoch else { return .idle }
        let audio = entry.textOnly ? nil : Self.readAudio(audioURL)
        let r = await client.upload(meta: meta, audio: audio, token: creds.token)
        guard store.epoch == epoch else { return .idle }
        switch r {
        case .ok:
          store.mutate { $0.markSent(entry.id, audio: audio != nil, revision: entry.revision) }
        case .gone: return .left
        case .unauthorized: return .authProblem
        case .tooLarge:
          if audio != nil {
            store.mutate { s in if let i = s.pending.firstIndex(where: { $0.id == entry.id }) { s.pending[i].textOnly = true } }
          } else {
            store.mutate { s in s.pending.removeAll { $0.id == entry.id } }   // even the text is too big: drop it
          }
        case .rejected, .badCode:
          store.mutate { s in s.pending.removeAll { $0.id == entry.id } }   // the request itself is wrong: retrying never helps
        case .rateLimited(let after): return pushAll(by: after ?? ImproveWire.backoff(tries: entry.tries), from: t)
        case .server, .network, .insecure:
          let until = t.addingTimeInterval(ImproveWire.backoff(tries: entry.tries))
          store.mutate { s in if let i = s.pending.firstIndex(where: { $0.id == entry.id }) { s.pending[i].tries += 1; s.pending[i].notBefore = until } }
          return .waiting(until: until)
        }
      }
    }
    return nextWake(uploads: isUploading())
  }

  /// Everything queued waits at least `seconds` more (the server asked us to slow down).
  private func pushAll(by seconds: TimeInterval, from t: Date) -> ImproveOutcome {
    let until = t.addingTimeInterval(max(1, seconds))
    store.mutate { s in
      for i in s.pending.indices { s.pending[i].notBefore = max(s.pending[i].notBefore, until) }
      for i in s.deletes.indices { s.deletes[i].notBefore = max(s.deletes[i].notBefore, until) }
    }
    return .waiting(until: until)
  }

  private func nextWake(uploads: Bool) -> ImproveOutcome {
    let s = store.snapshot
    let times = (uploads ? s.pending.map(\.notBefore) : []) + s.deletes.map(\.notBefore)
    guard let first = times.min() else { return .idle }
    return .waiting(until: first)
  }

  /// The clip's bytes, or nil (missing, not a regular file, or too big).
  static func readAudio(_ url: URL?) -> Data? {
    guard let url else { return nil }
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var st = stat()
    guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size > 0, Int(st.st_size) <= maxAudioBytes else { return nil }
    let d = FileHandle(fileDescriptor: fd, closeOnDealloc: false).readDataToEndOfFile()
    return d.isEmpty ? nil : d
  }
}
