import Foundation
import JSICore

// `JustSayIt --check-stores` also runs these: the Improvement Program against a mocked URLSession (`ImproveMockProtocol`),
// a fake Keychain, isolated UserDefaults suites and temporary files. Never the real server, Keychain, support folder or
// `UserDefaults.standard`: a self-check once wiped the real history, so every store here is built from a throwaway place.

/// Answers every request itself: nothing leaves this process.
final class ImproveMockProtocol: URLProtocol, @unchecked Sendable {
  struct Seen {
    var method: String
    var path: String
    var query: String
    var authorization: String?
    var contentType: String?
    var body: Data
    var url: String
  }
  typealias Reply = (status: Int, body: String, headers: [String: String])

  private static let lock = NSLock()
  private static var seenList: [Seen] = []
  private static var responder: (Seen) -> Reply? = { _ in nil }

  static func reset(_ responder: @escaping (Seen) -> Reply?) {
    lock.lock(); seenList = []; Self.responder = responder; lock.unlock()
  }
  static var seen: [Seen] { lock.lock(); defer { lock.unlock() }; return seenList }

  static func session() -> URLSession {
    let c = URLSessionConfiguration.ephemeral
    c.protocolClasses = [ImproveMockProtocol.self]
    return URLSession(configuration: c)
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    let req = request
    var body = req.httpBody ?? Data()
    if body.isEmpty, let s = req.httpBodyStream {
      s.open()
      var buf = [UInt8](repeating: 0, count: 16384)
      while s.hasBytesAvailable {
        let n = s.read(&buf, maxLength: buf.count)
        if n <= 0 { break }
        body.append(buf, count: n)
      }
      s.close()
    }
    let seen = Seen(method: req.httpMethod ?? "GET", path: req.url?.path ?? "", query: req.url?.query ?? "",
                    authorization: req.value(forHTTPHeaderField: "Authorization"),
                    contentType: req.value(forHTTPHeaderField: "Content-Type"), body: body, url: req.url?.absoluteString ?? "")
    Self.lock.lock(); Self.seenList.append(seen); let responder = Self.responder; Self.lock.unlock()
    guard let reply = responder(seen), let url = req.url,
          let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers) else {
      client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
      return
    }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

/// A Keychain that refuses to save (to check that a failed save is never taken for a join).
final class RefusingImproveCredentials: ImproveCredentialStore, @unchecked Sendable {
  func load() -> ImproveCredentials? { nil }
  func save(_ c: ImproveCredentials) -> Bool { false }
  func clear() -> Bool { true }
}

private final class FakeClock: @unchecked Sendable {
  var t = Date(timeIntervalSince1970: 1_800_000_000)
}

@MainActor
enum ImproveChecks {
  static func run() -> [String] {
    var fails: [String] = []
    func check(_ ok: Bool, _ what: String) { if !ok { fails.append("improve: " + what) } }

    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("jsi-improve-check-\(UUID().uuidString)", isDirectory: true)
    try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)
    let suiteName = "justsayit.selfcheck.improve.\(UUID().uuidString)"
    let suite = UserDefaults(suiteName: suiteName)!
    defer {
      try? fm.removeItem(at: tmp)
      suite.removePersistentDomain(forName: suiteName)
    }
    let base = "https://improve.test"
    let clock = FakeClock()

    /// Runs an async step on the main actor while the run loop keeps turning (URLSession answers come back through it).
    func await_<T>(_ what: String, _ op: @escaping @MainActor () async -> T) -> T? {
      var result: T?
      var done = false
      Task { @MainActor in result = await op(); done = true }
      let deadline = Date().addingTimeInterval(20)
      while !done && Date() < deadline { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
      if !done { fails.append("improve: timed out: " + what) }
      return result
    }

    /// The `meta` JSON of an upload body, as a dictionary.
    func metaObject(_ body: String) -> [String: Any] {
      guard let start = body.range(of: "Content-Type: application/json\r\n\r\n"), let end = body.range(of: "\r\n--", range: start.upperBound..<body.endIndex) else { return [:] }
      return (try? JSONSerialization.jsonObject(with: Data(body[start.upperBound..<end.lowerBound].utf8))) as? [String: Any] ?? [:]
    }

    // MARK: the invite link
    check(ImproveLink.code(from: URL(string: "justsayit://improve?code=AB12-cd_9")!) == "AB12-cd_9", "link: the code is read, case kept")
    check(ImproveLink.isImproveLink(URL(string: "justsayit://improve")!) && ImproveLink.code(from: URL(string: "justsayit://improve")!) == nil, "link: no code is still an improve link")
    check(!ImproveLink.isImproveLink(URL(string: "justsayit://license?key=x")!) && !ImproveLink.isImproveLink(URL(string: "https://improve?code=x")!), "link: other links are not improve links")
    check(ImproveLink.code(from: URL(string: "justsayit://improve?code=%20abc%20")!) == "abc", "link: spaces around a code are trimmed")
    check(ImproveLink.code(from: URL(string: "justsayit://improve?code=a%20b")!) == nil && ImproveLink.code(from: URL(string: "justsayit://improve?code=a;b")!) == nil
          && ImproveLink.code(from: URL(string: "justsayit://improve?code=" + String(repeating: "a", count: 65))!) == nil, "link: odd characters and long codes are refused")

    // MARK: engine
    check(ImproveCapture(raw: "r", usedCloud: false).engine(plan: .managed) == .local
          && ImproveCapture(raw: "r", usedCloud: true).engine(plan: .managed) == .cloud
          && ImproveCapture(raw: "r", usedCloud: true).engine(plan: .byok) == .byok, "engine: local unless a cloud step ran, then the plan in use")

    // MARK: the upload body matches the contract
    do {
      let id = UUID().uuidString.lowercased()
      let meta = ImproveMeta(id: id, date: ImproveWire.iso(Date(timeIntervalSince1970: 1_800_000_000)), lang: "yue", mode: "spoken",
                             rawText: "raw 你好", finalText: "final 你好", engine: "byok", appVersion: "0.5.6", speechSeconds: 3.5, note: "heard as zh")
      let audio = Data([1, 2, 3, 255, 0, 7])
      let req = ImproveWire.uploadRequest(base: base, token: "tok", meta: meta, audio: audio, boundary: "BOUND")
      check(req?.httpMethod == "POST" && req?.url?.absoluteString == base + "/improve/upload", "upload: POST /improve/upload")
      check(req?.value(forHTTPHeaderField: "Authorization") == "Bearer tok", "upload: Bearer token")
      check(req?.value(forHTTPHeaderField: "Content-Type") == "multipart/form-data; boundary=BOUND", "upload: multipart content type")
      let body = req?.httpBody ?? Data()
      let metaHead = Data("--BOUND\r\nContent-Disposition: form-data; name=\"meta\"\r\nContent-Type: application/json\r\n\r\n".utf8)
      check(body.starts(with: metaHead), "upload: the first part is `meta`, JSON")
      if let jsonEnd = body.range(of: Data("\r\n--BOUND\r\n".utf8)) {
        let json = body.subdata(in: metaHead.count..<jsonEnd.lowerBound)
        let obj = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] ?? [:]
        check(Set(obj.keys) == ["id", "date", "lang", "mode", "rawText", "finalText", "engine", "appVersion", "speechSeconds", "note"], "upload: meta has exactly the contract keys")
        check(obj["id"] as? String == id && obj["engine"] as? String == "byok" && obj["rawText"] as? String == "raw 你好"
              && obj["finalText"] as? String == "final 你好" && obj["speechSeconds"] as? Double == 3.5 && obj["note"] as? String == "heard as zh", "upload: meta values")
        check((obj["date"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) } == Date(timeIntervalSince1970: 1_800_000_000), "upload: date is ISO 8601")
        let audioHead = Data("\r\n--BOUND\r\nContent-Disposition: form-data; name=\"audio\"; filename=\"\(id).m4a\"\r\nContent-Type: audio/mp4\r\n\r\n".utf8)
        let rest = body.subdata(in: jsonEnd.lowerBound..<body.count)
        check(rest == audioHead + audio + Data("\r\n--BOUND--\r\n".utf8), "upload: then `audio` (m4a bytes), then the closing boundary")
      } else {
        fails.append("improve: upload: no boundary after meta")
      }
      var textOnly = meta
      textOnly.note = nil
      let t = ImproveWire.uploadRequest(base: base, token: "tok", meta: textOnly, audio: nil, boundary: "BOUND")?.httpBody ?? Data()
      check(!String(decoding: t, as: UTF8.self).contains("name=\"audio\"") && !String(decoding: t, as: UTF8.self).contains("\"note\"")
            && t.suffix(Data("--BOUND--\r\n".utf8).count) == Data("--BOUND--\r\n".utf8), "upload: no recording = no audio part; no note = no note key")
      check(ImproveWire.uploadRequest(base: "http://improve.test", token: "tok", meta: meta, audio: nil) == nil
            && ImproveWire.joinRequest(base: "http://improve.test", code: "x", device: "d", appVersion: "1") == nil
            && ImproveWire.url(base: "https://user:pw@improve.test", path: "/improve/join") == nil, "only https, no user name in the address")
      // The correction rides in the same `meta`; an update leaves out what the app no longer has.
      var corrected = meta
      corrected.correctText = "final 你好!"; corrected.correctLang = "yue"; corrected.mistake = ImproveMistake.wrongWord.rawValue
      let cBody = String(decoding: ImproveWire.uploadRequest(base: base, token: "tok", meta: corrected, audio: nil, boundary: "BOUND")?.httpBody ?? Data(), as: UTF8.self)
      let cObj = metaObject(cBody)
      check(Set(cObj.keys) == ["id", "date", "lang", "mode", "rawText", "finalText", "engine", "appVersion", "speechSeconds", "note", "correctText", "correctLang", "mistake"]
            && cObj["correctText"] as? String == "final 你好!" && cObj["correctLang"] as? String == "yue" && cObj["mistake"] as? String == "wrong_word", "upload: correctText, correctLang and mistake are in the multipart meta")
      corrected.update = true
      let uObj = metaObject(String(decoding: ImproveWire.uploadRequest(base: base, token: "tok", meta: corrected, audio: nil, boundary: "BOUND")?.httpBody ?? Data(), as: UTF8.self))
      check(Set(uObj.keys) == ["id", "date", "lang", "mode", "finalText", "speechSeconds", "note", "correctText", "correctLang", "mistake"], "upload: an update leaves out rawText, engine and appVersion")
      check(Set(ImproveMistake.allCases.map(\.rawValue)) == ["wrong_word", "missed_word", "extra_word", "punctuation", "language", "ok", "other"], "mistake tags match the server list")
      let del = ImproveWire.deleteRequest(base: base, token: "tok", id: id)
      check(del?.httpMethod == "DELETE" && del?.url?.absoluteString == base + "/improve/item?id=" + id && del?.value(forHTTPHeaderField: "Authorization") == "Bearer tok", "delete: DELETE /improve/item?id=<uuid> with Bearer")
      check(ImproveWire.statusRequest(base: base, token: "t")?.httpMethod == "GET" && ImproveWire.statusRequest(base: base, token: "t")?.url?.path == "/improve/status"
            && ImproveWire.leaveRequest(base: base, token: "t")?.httpMethod == "POST" && ImproveWire.leaveRequest(base: base, token: "t")?.url?.path == "/improve/leave", "status is GET, leave is POST")
      let join = ImproveWire.joinRequest(base: base, code: "C-1", device: "Mac14,5", appVersion: "0.5.6")
      let jobj = (join?.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) }) as? [String: String]
      check(join?.url?.path == "/improve/join" && jobj == ["code": "C-1", "device": "Mac14,5", "appVersion": "0.5.6"] && join?.value(forHTTPHeaderField: "Authorization") == nil, "join: JSON {code, device, appVersion}, no token")
      check(ImproveWire.classify(status: 410, data: Data(), retryAfter: nil) == .gone && ImproveWire.classify(status: 401, data: Data(), retryAfter: nil) == .unauthorized
            && ImproveWire.classify(status: 413, data: Data(), retryAfter: nil) == .tooLarge && ImproveWire.classify(status: 429, data: Data(), retryAfter: "90") == .rateLimited(90)
            && ImproveWire.classify(status: 429, data: Data(), retryAfter: nil) == .rateLimited(nil) && ImproveWire.classify(status: 403, data: Data(), retryAfter: nil) == .badCode
            && ImproveWire.classify(status: 503, data: Data(), retryAfter: nil) == .server(503), "status codes are read as the contract says")
      check(ImproveWire.backoff(tries: 0) == 30 && ImproveWire.backoff(tries: 1) == 60 && ImproveWire.backoff(tries: 20) == 3600, "back-off doubles from 30 s up to an hour")
    }

    // MARK: the queue survives a restart (a temporary file, mode 0600)
    do {
      let file = tmp.appendingPathComponent("queue/improve-queue.json")
      let a = ImproveStateStore(url: file)
      let t = Date(timeIntervalSince1970: 1_800_000_000)
      a.mutate { s in
        s.pending.append(ImproveEntry(id: "11111111-1111-1111-1111-111111111111", raw: "raw", engine: "cloud", enqueued: t, notBefore: t, tries: 2, textOnly: true))
        s.sent = ["22222222-2222-2222-2222-222222222222"]; s.sentCount = 4
        s.deletes.append(ImproveDelete(id: "33333333-3333-3333-3333-333333333333", notBefore: t, tries: 1))
      }
      a.flush()
      var st = stat()
      check(lstat(file.path, &st) == 0 && st.st_mode & 0o777 == 0o600, "queue file: mode 0600")
      check(lstat(file.deletingLastPathComponent().path, &st) == 0 && st.st_mode & 0o777 == 0o700, "queue folder: mode 0700")
      let b = ImproveStateStore(url: file)
      check(b.snapshot == a.snapshot && b.snapshot.pending.first?.raw == "raw" && b.snapshot.pending.first?.textOnly == true && b.snapshot.sentCount == 4, "queue: pending, sent and deletes come back after a restart")
      let before = a.epoch
      a.reset()
      a.flush()
      check(a.snapshot == ImproveState() && a.epoch == before + 1 && !fm.fileExists(atPath: file.path), "queue: reset clears it, deletes the file and starts a new epoch")
      try? "not json".write(to: file, atomically: true, encoding: .utf8)
      check(ImproveStateStore(url: file).snapshot == ImproveState(), "queue: an unreadable file starts empty")
    }

    // MARK: the program, against the mock
    struct Fixture {
      var program: ImprovementProgram
      var history: HistoryStore
      var creds: PreviewImproveCredentials
      var store: ImproveStateStore
      var recordings: RecordingStore
    }
    func fixture(joined: Bool, base: String = base, paused: Bool = false, store: ImproveStateStore? = nil) -> Fixture {
      suite.set(paused, forKey: ImprovementProgram.pausedKey)
      let rec = RecordingStore(directory: tmp.appendingPathComponent("rec-\(UUID().uuidString)", isDirectory: true))
      let history = HistoryStore(url: nil, retention: .forever, recordings: rec, keepRecordings: true)
      let creds = PreviewImproveCredentials(joined ? ImproveCredentials(participant: "p1", token: "tok1") : nil)
      let st = store ?? ImproveStateStore(url: nil)
      let p = ImprovementProgram(credentials: creds, store: st, client: ImproveClient(baseURL: base, session: ImproveMockProtocol.session()),
                                 defaults: suite, history: { history }, appVersion: "9.9.9", live: false, now: { clock.t })
      p.start()
      let deadline = Date().addingTimeInterval(5)
      while !p.loaded && Date() < deadline { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
      return Fixture(program: p, history: history, creds: creds, store: st, recordings: rec)
    }
    /// A History row, optionally with a recording on disk.
    func addRow(_ f: Fixture, text: String, audio: Bool, note: String? = nil) -> UUID {
      let id = f.history.add(text: text, lang: "en", mode: "spoken", speechSeconds: 2, date: clock.t)!
      if audio {
        // A real (tiny) m4a, written by History's own queue like in the app.
        f.history.attachRecording(samples: (0..<8000).map { sinf(Float($0) * 0.05) * 0.3 }, to: id)
        f.history.flush()
      }
      if let note { f.history.annotate(id: id, trueLang: nil, correctText: nil, note: note) }
      return id
    }
    func uploads() -> [ImproveMockProtocol.Seen] { ImproveMockProtocol.seen.filter { $0.path == "/improve/upload" } }
    func bodyText(_ r: ImproveMockProtocol.Seen) -> String { String(decoding: r.body, as: UTF8.self) }
    func hasAudioPart(_ r: ImproveMockProtocol.Seen) -> Bool { bodyText(r).contains("name=\"audio\"") }
    func ok(_ body: String = "{}") -> ImproveMockProtocol.Reply { (200, body, [:]) }
    func sendNow(_ f: Fixture, advance: TimeInterval = 10) {
      clock.t = clock.t.addingTimeInterval(advance)
      _ = await_("send") { await f.program.runSenderNow() }
    }

    // Not joined: nothing is queued, nothing is sent.
    do {
      ImproveMockProtocol.reset { _ in ok() }
      let f = fixture(joined: false)
      let id = addRow(f, text: "before joining", audio: true)
      f.program.noteDictation(id: id, text: "before joining", capture: nil, plan: .local)
      sendNow(f)
      check(!f.program.joined && f.store.snapshot.pending.isEmpty && ImproveMockProtocol.seen.isEmpty, "off: nothing queued, nothing sent")
    }

    // Joining.
    do {
      ImproveMockProtocol.reset { r in
        guard r.path == "/improve/join" else { return ok() }
        let code = ((try? JSONSerialization.jsonObject(with: r.body)) as? [String: String])?["code"]
        switch code {
        case "GOOD-1": return ok(#"{"participant":"p-9","token":"t-9"}"#)
        case "BAD": return (403, "{}", [:])
        case "SLOW": return (429, "{}", [:])
        case "ODD": return ok("[]")
        default: return nil   // network error
        }
      }
      let f = fixture(joined: false)
      check(await_("bad code") { await f.program.join(code: "BAD") } == "That invite code isn't valid." && !f.program.joined && f.creds.load() == nil, "join: a bad code (403) says so and saves nothing")
      check(await_("slow") { await f.program.join(code: "SLOW") } == "Too many tries. Try again in a few minutes.", "join: 429 asks to wait")
      check(await_("odd") { await f.program.join(code: "ODD") } != nil && !f.program.joined, "join: an unreadable answer is not a join")
      check(await_("offline") { await f.program.join(code: "NET") } == "Couldn't reach the server. Check your connection." && !f.program.joined, "join: offline says so")
      check(await_("empty") { await f.program.join(code: "  ") } == "Enter your invite code.", "join: an empty code is refused before anything is sent")
      let sentBefore = ImproveMockProtocol.seen.count
      let r: String?? = await_("good") { await f.program.join(code: " GOOD-1 ") }
      check(r == .some(nil) && f.program.joined && f.creds.load() == ImproveCredentials(participant: "p-9", token: "t-9"), "join: a good code joins and keeps the id and token in the (fake) Keychain")
      let joinReq = ImproveMockProtocol.seen.dropFirst(sentBefore).first
      check(joinReq?.authorization == nil && joinReq?.method == "POST" && !(joinReq?.url ?? "").contains("t-9"), "join: no token is sent with the join")
      check(!f.program.paused && f.store.snapshot == ImproveState(), "join: starts running, empty, not paused")
    }

    // A Keychain that refuses to save: not joined, and the participant is removed from the server again.
    do {
      ImproveMockProtocol.reset { r in r.path == "/improve/join" ? ok(#"{"participant":"p","token":"t"}"#) : ok(#"{"ok":true}"#) }
      let rec = RecordingStore(directory: tmp.appendingPathComponent("rec-x"))
      let h = HistoryStore(url: nil, retention: .forever, recordings: rec)
      let p = ImprovementProgram(credentials: RefusingImproveCredentials(), store: ImproveStateStore(url: nil),
                                 client: ImproveClient(baseURL: base, session: ImproveMockProtocol.session()), defaults: suite, history: { h },
                                 appVersion: "9", live: false, now: { clock.t })
      let msg = await_("refusing keychain") { await p.join(code: "OK") }
      check((msg ?? nil)?.contains("Keychain") == true && !p.joined && ImproveMockProtocol.seen.contains { $0.path == "/improve/leave" && $0.authorization == "Bearer t" },
            "join: a Keychain that cannot save is not a join, and the server copy is removed")
    }

    // Queueing and sending.
    do {
      ImproveMockProtocol.reset { _ in ok() }
      let f = fixture(joined: true)
      let withAudio = addRow(f, text: "Send me please", audio: true, note: "check the name")
      let textOnly = addRow(f, text: "Only text", audio: false)
      let empty = addRow(f, text: "x", audio: false)
      f.program.noteDictation(id: withAudio, text: "Send me please", capture: ImproveCapture(raw: "send me pls", usedCloud: true), plan: .managed)
      f.program.noteDictation(id: textOnly, text: "Only text", capture: ImproveCapture(raw: "Only text", usedCloud: false), plan: .byok)
      f.program.noteDictation(id: empty, text: "   ", capture: nil, plan: .local)
      f.program.noteDictation(id: withAudio, text: "Send me please", capture: nil, plan: .local)   // twice: still one
      let q = f.store.snapshot.pending
      check(q.count == 2 && f.program.pendingCount == 2, "queue: two items queued, an empty one skipped, a repeat ignored")
      check(q.first?.engine == "cloud" && q.first?.raw == "send me pls" && q.last?.engine == "local" && q.last?.raw == nil, "queue: engine from the plan in use; raw kept only when it differs")
      sendNow(f, advance: 1)   // inside the 5 s delay: not due yet
      check(uploads().isEmpty, "send: a new dictation waits a few seconds (recording, note)")
      sendNow(f, advance: 10)
      let ups = uploads()
      check(ups.count == 2, "send: both are sent once due (got \(ups.count))")
      if ups.count == 2 {
        let s1 = String(decoding: ups[0].body, as: UTF8.self), s2 = String(decoding: ups[1].body, as: UTF8.self)
        check(s1.contains("name=\"audio\"") && s1.contains("filename=\"\(withAudio.uuidString.lowercased()).m4a\"") && s1.contains("\"note\":\"check the name\"") && s1.contains("\"rawText\":\"send me pls\"")
              && s1.contains("\"finalText\":\"Send me please\"") && s1.contains("\"engine\":\"cloud\"") && s1.contains("\"appVersion\":\"9.9.9\""), "send: recording, note, raw and final text, engine, version")
        check(!s2.contains("name=\"audio\"") && s2.contains("\"rawText\":\"Only text\"") && !s2.contains("\"note\""), "send: no recording = text only; raw falls back to the final text")
        check(ups.allSatisfy { $0.authorization == "Bearer tok1" && $0.url.hasPrefix("https://") }, "send: Bearer token, https")
      }
      check(f.store.snapshot.pending.isEmpty && f.program.isShared(withAudio) && f.program.isShared(textOnly) && f.program.sentCount == 2, "send: sent ones are marked Shared and counted")
      f.store.flush()
    }

    // Corrections: sent with the upload, and a note added or edited later goes again as an update of the same item.
    do {
      ImproveMockProtocol.reset { _ in ok() }
      let f = fixture(joined: true)
      let a = addRow(f, text: "send me please", audio: true)
      let c = addRow(f, text: "note before sending", audio: false)
      f.history.annotate(id: c, trueLang: "yue", correctText: "Note before sending.", note: nil, mistake: "punctuation")   // not queued yet: nothing to do
      check(f.store.snapshot.pending.isEmpty, "correction: a note on a row that is not queued does not queue it")
      f.program.noteDictation(id: a, text: "send me please", capture: ImproveCapture(raw: "send me pleas", usedCloud: false), plan: .local)
      f.program.noteDictation(id: c, text: "note before sending", capture: nil, plan: .local)
      sendNow(f)
      var ups = uploads()
      check(ups.count == 2, "correction: both rows are sent (got \(ups.count))")
      if ups.count == 2 {
        let oa = metaObject(bodyText(ups[0])), oc = metaObject(bodyText(ups[1]))
        check(oa["correctText"] == nil && oa["correctLang"] == nil && oa["mistake"] == nil && hasAudioPart(ups[0]), "correction: no note, no correction fields")
        check(oc["correctText"] as? String == "Note before sending." && oc["correctLang"] as? String == "yue" && oc["mistake"] as? String == "punctuation"
              && oc["rawText"] as? String == "note before sending", "correction: a note written before sending goes with the first upload")
      }
      check(f.store.snapshot.audioSent == [a.uuidString.lowercased()], "correction: remembers whose recording was sent")

      // A note added to a shared row: the same id again, text only because its recording went already.
      f.history.annotate(id: a, trueLang: "en", correctText: "Send me, please.", note: "comma", mistake: "wrong_word")
      let q = f.store.snapshot.pending
      check(q.count == 1 && q[0].id == a.uuidString.lowercased() && q[0].isUpdate && q[0].textOnly && f.program.isShared(a) && f.program.pendingCount == 1, "edit: a note on a shared row queues it again as a text-only update")
      sendNow(f, advance: 1)
      check(uploads().count == 2, "edit: the update waits a few seconds, so more edits can join it")
      sendNow(f, advance: 10)
      ups = uploads()
      check(ups.count == 3, "edit: the update is sent (got \(ups.count))")
      if ups.count == 3 {
        let o = metaObject(bodyText(ups[2]))
        check(!hasAudioPart(ups[2]) && o["id"] as? String == a.uuidString.lowercased() && o["correctText"] as? String == "Send me, please." && o["correctLang"] as? String == "en"
              && o["mistake"] as? String == "wrong_word" && o["note"] as? String == "comma" && o["finalText"] as? String == "send me please"
              && o["rawText"] == nil && o["engine"] == nil && o["appVersion"] == nil, "edit: same id, correction fields, no audio, no rawText / engine / appVersion")
      }
      check(f.store.snapshot.pending.isEmpty && f.program.sentCount == 2 && f.program.isShared(a), "edit: sent once more, not counted as a new item")

      // Editing again, then clearing the note: each goes out, and the last one has no correction fields.
      f.history.annotate(id: a, trueLang: "en", correctText: "Send me, please!", note: nil, mistake: "ok")
      f.history.annotate(id: a, trueLang: nil, correctText: nil, note: nil)   // nothing left: the note is cleared
      check(f.store.snapshot.pending.count == 1, "edit: several edits before it is sent make one update")
      sendNow(f)
      ups = uploads()
      if ups.count == 4 {
        let o = metaObject(bodyText(ups[3]))
        check(o["correctText"] == nil && o["correctLang"] == nil && o["mistake"] == nil && o["note"] == nil && o["id"] as? String == a.uuidString.lowercased(), "edit: clearing the note sends the item again without the correction")
      } else {
        fails.append("improve: edit: clearing the note was not sent (got \(ups.count) uploads)")
      }

      // "Correct text" equal to what was typed is not a correction, unless the person said it was all good.
      let same = addRow(f, text: "already right", audio: false)
      f.history.annotate(id: same, trueLang: "en", correctText: "already right", note: nil)
      f.program.noteDictation(id: same, text: "already right", capture: nil, plan: .local)
      let tick = ImproveMockProtocol.seen.count
      sendNow(f)
      let sameUp = ImproveMockProtocol.seen.dropFirst(tick).first { $0.path == "/improve/upload" }
      check(sameUp.map { metaObject(bodyText($0))["correctText"] == nil && metaObject(bodyText($0))["correctLang"] as? String == "en" } == true, "correction: unchanged text is not sent as a correction")
      f.history.annotate(id: same, trueLang: "en", correctText: "already right", note: nil, mistake: "ok")
      sendNow(f)
      let okUp = uploads().last
      check(okUp.map { metaObject(bodyText($0))["correctText"] as? String == "already right" && metaObject(bodyText($0))["mistake"] as? String == "ok" } == true, "correction: 'All good' sends the text as confirmed")

      // Longer than the server takes: cut at 20,000 characters, not refused.
      let long = addRow(f, text: "short", audio: false)
      f.history.annotate(id: long, trueLang: nil, correctText: String(repeating: "字", count: 20_050), note: nil)
      f.program.noteDictation(id: long, text: "short", capture: nil, plan: .local)
      sendNow(f)
      check((uploads().last.map { (metaObject(bodyText($0))["correctText"] as? String)?.unicodeScalars.count } ?? nil) == 20_000, "correction: cut at 20,000 characters")

      // Edited while waiting: no second entry, the latest note is read when it is sent.
      let w = addRow(f, text: "waiting row", audio: false)
      f.program.noteDictation(id: w, text: "waiting row", capture: nil, plan: .local)
      f.history.annotate(id: w, trueLang: nil, correctText: "Waiting row.", note: nil, mistake: "punctuation")
      check(f.store.snapshot.pending.filter { $0.id == w.uuidString.lowercased() }.count == 1 && f.store.snapshot.pending.last?.revision == 1 && f.store.snapshot.pending.last?.isUpdate == false, "edit: a row still waiting stays one entry")
      sendNow(f)
      check(uploads().last.map { metaObject(bodyText($0))["correctText"] as? String == "Waiting row." } == true, "edit: a waiting row goes with its latest note")

      // A note changed while the upload is running is not lost.
      var st = ImproveState()
      st.pending = [ImproveEntry(id: "x", engine: "local", enqueued: clock.t, notBefore: clock.t, revision: 1)]
      st.markSent("x", audio: true, revision: 0)
      check(st.pending.count == 1 && st.pending[0].isUpdate && st.pending[0].textOnly && st.sent == ["x"] && st.audioSent == ["x"] && st.sentCount == 1, "edit during a send: stays queued as a text-only update")
      st.markSent("x", revision: 1)
      check(st.pending.isEmpty && st.sentCount == 1, "no edit during the send: the entry is done")
    }

    // An edit queues nothing when the person is not joined, or has paused. A row that was never shared is not touched.
    do {
      ImproveMockProtocol.reset { _ in ok() }
      let off = fixture(joined: false)
      let o = addRow(off, text: "not in the program", audio: true)
      off.store.mutate { $0.sent.append(o.uuidString.lowercased()) }   // even a stale mark must not send anything
      off.history.annotate(id: o, trueLang: "en", correctText: "Not in the program.", note: "x", mistake: "other")
      sendNow(off)
      check(off.store.snapshot.pending.isEmpty && ImproveMockProtocol.seen.isEmpty, "edit: not joined: nothing is queued or sent")

      let f = fixture(joined: true)
      let a = addRow(f, text: "shared before pause", audio: false)
      f.program.noteDictation(id: a, text: "shared before pause", capture: nil, plan: .local)
      sendNow(f)
      let sentSoFar = uploads().count
      f.program.setPaused(true)
      f.history.annotate(id: a, trueLang: "en", correctText: "Shared before pause.", note: nil, mistake: "punctuation")
      sendNow(f)
      check(f.store.snapshot.pending.isEmpty && uploads().count == sentSoFar, "edit: paused: nothing is queued or sent")
      f.program.setPaused(false)
      f.history.annotate(id: a, trueLang: "en", correctText: "Shared before pause!", note: nil, mistake: "punctuation")
      check(f.store.snapshot.pending.count == 1, "edit: after resuming, an edit is queued again")

      ImproveMockProtocol.reset { _ in ok() }
      let g = fixture(joined: true)
      let never = addRow(g, text: "never shared", audio: false)
      g.history.annotate(id: never, trueLang: "en", correctText: "Never shared.", note: nil, mistake: "other")
      sendNow(g)
      check(g.store.snapshot.pending.isEmpty && ImproveMockProtocol.seen.isEmpty, "edit: a row that was never queued is not sent")
      let insecure = fixture(joined: true, base: "http://improve.test")
      let h = addRow(insecure, text: "plain http", audio: false)
      insecure.store.mutate { $0.sent.append(h.uuidString.lowercased()) }
      insecure.history.annotate(id: h, trueLang: "en", correctText: "Plain http.", note: nil)
      check(insecure.store.snapshot.pending.isEmpty, "edit: http: nothing is queued")
    }

    // A shared row whose recording did not go the first time sends it with the update.
    do {
      let box = NSLock()
      var n = 0
      ImproveMockProtocol.reset { r in
        guard r.path == "/improve/upload" else { return ok() }
        box.lock(); defer { box.unlock() }
        n += 1
        return n == 1 ? (413, "{}", [:]) : ok()   // the first try (with the recording) is too big, the second (text only) goes
      }
      let f = fixture(joined: true)
      let a = addRow(f, text: "big recording", audio: true)
      f.program.noteDictation(id: a, text: "big recording", capture: nil, plan: .local)
      sendNow(f)
      check(f.program.isShared(a) && f.store.snapshot.audioSent.isEmpty, "update with audio: the item went text only, so no recording is on the server")
      f.history.annotate(id: a, trueLang: "en", correctText: "Big recording.", note: nil, mistake: "other")
      check(f.store.snapshot.pending.first.map { $0.isUpdate && !$0.textOnly } == true, "update with audio: the update is not text only")
      sendNow(f)
      let u = uploads()
      check(u.count == 3 && hasAudioPart(u[2]) && metaObject(bodyText(u[2]))["correctText"] as? String == "Big recording." && f.store.snapshot.audioSent == [a.uuidString.lowercased()], "update with audio: sent with its recording this time")
    }

    // Paused: nothing is queued, and what was queued does not go until it is resumed.
    do {
      ImproveMockProtocol.reset { _ in ok() }
      let f = fixture(joined: true)
      let a = addRow(f, text: "queued before pause", audio: false)
      f.program.noteDictation(id: a, text: "queued before pause", capture: nil, plan: .local)
      f.program.setPaused(true)
      check(suite.bool(forKey: ImprovementProgram.pausedKey), "pause: kept in the isolated defaults")
      let b = addRow(f, text: "while paused", audio: false)
      f.program.noteDictation(id: b, text: "while paused", capture: nil, plan: .local)
      sendNow(f)
      check(uploads().isEmpty && f.store.snapshot.pending.map(\.id) == [a.uuidString.lowercased()], "pause: nothing queued while paused, and nothing sent")
      f.program.setPaused(false)
      sendNow(f)
      check(uploads().count == 1 && f.store.snapshot.pending.isEmpty, "pause: resuming sends what was queued before the pause (not what was said during it)")
    }

    // A row that is gone, or an https-less server: nothing is sent.
    do {
      ImproveMockProtocol.reset { _ in ok() }
      let f = fixture(joined: true)
      let a = addRow(f, text: "will be deleted", audio: false)
      f.program.noteDictation(id: a, text: "will be deleted", capture: nil, plan: .local)
      f.history.delete(id: a)   // before it was sent: taken off the queue, no server call needed
      sendNow(f)
      check(uploads().isEmpty && f.store.snapshot.pending.isEmpty && !ImproveMockProtocol.seen.contains { $0.method == "DELETE" }, "a row deleted before it was sent is just forgotten")
      let insecure = fixture(joined: true, base: "http://improve.test")
      let b = addRow(insecure, text: "plain http", audio: false)
      insecure.program.noteDictation(id: b, text: "plain http", capture: nil, plan: .local)
      sendNow(insecure)
      check(insecure.store.snapshot.pending.isEmpty && ImproveMockProtocol.seen.isEmpty, "http: never queued, never sent")
      check(await_("http join") { await insecure.program.join(code: "X") } != nil && ImproveMockProtocol.seen.isEmpty, "http: a join is refused before anything is sent")
    }

    // What the server says back.
    do {
      func run(_ replies: [ImproveMockProtocol.Reply?], audio: Bool = false) -> (Fixture, UUID) {
        let box = NSLock()
        var n = 0
        ImproveMockProtocol.reset { _ in
          box.lock(); defer { box.unlock() }
          let r = n < replies.count ? replies[n] : replies.last ?? nil
          n += 1
          return r
        }
        let f = fixture(joined: true)
        let id = addRow(f, text: "hello there", audio: audio)
        f.program.noteDictation(id: id, text: "hello there", capture: nil, plan: .local)
        sendNow(f)
        return (f, id)
      }
      var (f, _) = run([(429, "{}", ["Retry-After": "120"])])
      var e = f.store.snapshot.pending.first
      check(uploads().count == 1 && e != nil && e!.notBefore >= clock.t.addingTimeInterval(119), "429: kept, and asked again after Retry-After")
      (f, _) = run([(500, "{}", [:])])
      e = f.store.snapshot.pending.first
      check(e?.tries == 1 && e!.notBefore > clock.t, "500: kept, tries counted, backed off")
      (f, _) = run([nil])
      check(f.store.snapshot.pending.first?.tries == 1 && !f.program.authProblem && f.program.joined, "offline: kept for later, still joined, no error")
      (f, _) = run([(400, "{}", [:])])
      check(f.store.snapshot.pending.isEmpty && f.program.sentCount == 0, "400: dropped (retrying never helps), not counted as sent")
      (f, _) = run([(413, "{}", [:]), ok()], audio: true)
      let u = uploads()
      check(u.count == 2 && String(decoding: u[0].body, as: UTF8.self).contains("name=\"audio\"") && !String(decoding: u[1].body, as: UTF8.self).contains("name=\"audio\"")
            && f.store.snapshot.pending.isEmpty && f.program.sentCount == 1, "413 with a recording: sent again as text only")
      (f, _) = run([(401, "{}", [:])])
      check(f.program.authProblem && f.program.joined && f.store.snapshot.pending.count == 1, "401: stops and says so, keeps the queue, does not leave")
      let more = addRow(f, text: "after 401", audio: false)
      f.program.noteDictation(id: more, text: "after 401", capture: nil, plan: .local)
      check(f.store.snapshot.pending.count == 1, "401: nothing more is queued until the person acts")
      (f, _) = run([(410, "{}", [:])])
      check(!f.program.joined && f.creds.load() == nil && f.store.snapshot == ImproveState() && f.program.sentIds.isEmpty && f.program.message != nil, "410: treated as left: Keychain and queue cleared")
    }

    // Removing one item, and deleting a History row while joined.
    do {
      ImproveMockProtocol.reset { _ in ok() }
      let f = fixture(joined: true)
      let a = addRow(f, text: "shared one", audio: false), b = addRow(f, text: "shared two", audio: false), c = addRow(f, text: "waiting", audio: false)
      for (id, t) in [(a, "shared one"), (b, "shared two")] { f.program.noteDictation(id: id, text: t, capture: nil, plan: .local) }
      sendNow(f)
      f.program.noteDictation(id: c, text: "waiting", capture: nil, plan: .local)
      check(f.program.isShared(a) && f.program.isShared(b) && f.program.isPending(c), "shared and waiting rows are told apart")
      f.program.setPaused(true)   // removing still works while paused
      f.program.removeFromProgram(a)
      sendNow(f)
      let dels = ImproveMockProtocol.seen.filter { $0.method == "DELETE" }
      check(dels.count == 1 && dels[0].path == "/improve/item" && dels[0].query == "id=" + a.uuidString.lowercased() && dels[0].authorization == "Bearer tok1", "remove: DELETE /improve/item?id=… with Bearer, even while paused")
      check(!f.program.isShared(a) && f.program.isShared(b) && f.store.snapshot.deletes.isEmpty && f.program.sentCount == 1, "remove: the row is no longer Shared")
      f.history.delete(id: b)   // deleting a shared row also deletes it on the server
      f.history.delete(id: c)   // a waiting row is only taken off the queue
      sendNow(f)
      let dels2 = ImproveMockProtocol.seen.filter { $0.method == "DELETE" }
      check(dels2.count == 2 && dels2[1].query == "id=" + b.uuidString.lowercased() && !f.program.isPending(c) && !f.program.isShared(b), "History delete: the server copy goes too; a row never sent needs no call")
      // A failed delete is retried, not forgotten.
      ImproveMockProtocol.reset { _ in (500, "{}", [:]) }
      let d = addRow(f, text: "again", audio: false)
      f.store.mutate { $0.sent.append(d.uuidString.lowercased()); $0.sentCount += 1 }
      f.history.delete(id: d)
      sendNow(f)
      check(f.store.snapshot.deletes.count == 1 && f.store.snapshot.deletes[0].tries == 1, "a failed server delete stays queued with back-off")
      f.history.clearAll()
    }

    // Leaving.
    do {
      var online = false
      let lock = NSLock()
      ImproveMockProtocol.reset { r in
        lock.lock(); defer { lock.unlock() }
        guard r.path == "/improve/leave" else { return ok() }
        return online ? ok(#"{"ok":true,"deleted":7}"#) : nil
      }
      let f = fixture(joined: true)
      let a = addRow(f, text: "will leave", audio: false)
      f.program.noteDictation(id: a, text: "will leave", capture: nil, plan: .local)
      sendNow(f)
      let leftOffline = await_("leave offline") { await f.program.leave() }
      check(leftOffline == false && f.program.joined && f.creds.load() != nil && f.program.isShared(a) && f.program.messageIsError
            && (f.program.message ?? "").contains("nothing was deleted"), "leave offline: stays joined, keeps everything, says nothing was deleted")
      lock.lock(); online = true; lock.unlock()
      let left = await_("leave online") { await f.program.leave() }
      check(left == true && !f.program.joined && f.creds.load() == nil && f.store.snapshot == ImproveState() && f.program.sentIds.isEmpty
            && f.program.message == "Left. Your data was deleted." && !f.program.messageIsError, "leave: the Keychain, the queue and the marks are cleared only after the server confirmed")
      let leaveCall = ImproveMockProtocol.seen.last { $0.path == "/improve/leave" }
      check(leaveCall?.method == "POST" && leaveCall?.authorization == "Bearer tok1", "leave: POST /improve/leave with Bearer")
      ImproveMockProtocol.reset { _ in ok(#"{"ok":false}"#) }
      let g = fixture(joined: true)
      check(await_("leave not ok") { await g.program.leave() } == false && g.program.joined, "leave: an answer that is not ok is not a leave")
    }

    check(HistoryStore(url: nil).onUserDelete == nil, "a plain History store has no program attached")
    return fails
  }
}
