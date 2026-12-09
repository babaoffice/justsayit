import Combine
import Foundation
import JSICore
import JSIEngine

// `JustSayIt --check-stores` and `--selftest-ui` run these: redaction, the log file, the report contents, the automatic-reports
// setting, the queue (10 a day, one per signature, retry, persistence), the "did the last run end cleanly" mark and the crash
// summary. Everything runs against a mocked URLSession (`ImproveMockProtocol`), isolated UserDefaults suites and temporary folders.
// Never the real server, the real support folder or `UserDefaults.standard`: a self-check once wiped the real history.

private final class DiagFlag<T: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var v: T
  init(_ v: T) { self.v = v }
  var value: T { get { lock.lock(); defer { lock.unlock() }; return v } set { lock.lock(); v = newValue; lock.unlock() } }
}

@MainActor
enum DiagChecks {
  static func run() -> [String] {
    var fails: [String] = []
    func check(_ ok: Bool, _ what: String) { if !ok { fails.append("diag: " + what) } }

    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("jsi-diag-check-\(UUID().uuidString)", isDirectory: true)
    try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)
    let suiteName = "justsayit.selfcheck.diag.\(UUID().uuidString)"
    let suite = UserDefaults(suiteName: suiteName)!
    defer {
      try? fm.removeItem(at: tmp)
      suite.removePersistentDomain(forName: suiteName)
    }
    check(suite !== UserDefaults.standard && !tmp.path.contains("Application Support"), "the checks use their own defaults suite and a temporary folder")

    func await_<T>(_ what: String, _ op: @escaping @MainActor () async -> T) -> T? {
      var result: T?
      var done = false
      Task { @MainActor in result = await op(); done = true }
      let deadline = Date().addingTimeInterval(20)
      while !done && Date() < deadline { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
      if !done { fails.append("diag: timed out: " + what) }
      return result
    }
    func spin(_ s: TimeInterval = 0.15) {
      let end = Date().addingTimeInterval(s)
      while Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
    }

    // MARK: redaction
    do {
      let home = NSHomeDirectory()
      let a = DiagRedactor.line("could not open /Users/someone/Library/Application Support/JustSayIt/models/x.onnx and /Users/other/Documents/a.txt", homes: ["/Users/someone"])
      check(a == "could not open ~/Library/Application Support/JustSayIt/models/x.onnx and ~/Documents/a.txt", "redact: a home path becomes ~ (also another user's): \(a)")
      let b = DiagRedactor.line("model at \(home)/Library/Application Support/JustSayIt/models/m.bin missing")
      check(!b.contains(home) && b.hasPrefix("model at ~/Library/"), "redact: this Mac's real home folder becomes ~")
      let secrets: [(String, String)] = [
        ("sk-proj-abcdefghijklmnopqrstuvwx1234", "abcdefghijklmnopqrstuvwx"),
        ("gsk_AbCdEfGhIjKlMnOpQrSt12345678", "AbCdEfGhIjKlMnOpQrSt"),
        ("AIzaSyA-1234567890abcdefghijklmnopqrstu", "1234567890abcdefghij"),
        ("Bearer eyJhbGciOi.abc-def_123", "eyJhbGciOi"),
        ("api_key=hunter2hunter2", "hunter2"),
        ("licence: AAAAAAAAAAAAAAAAAAAAAA.BBBBBBBBBBBBBBBBBBBBBB", "AAAAAAAAAAAA"),
        ("eyJ2IjoxLCJpZCI6ImxpY18xMjMifQ.MEUCIQDabcdefghijklmnopqrstuvwxyz0123", "MEUCIQDabcdef"),
        ("p_ABCDEFGHIJKLMNOP.0123456789abcdef0123456789abcdef", "0123456789abcdef"),
        ("token=xyz-secret-value", "xyz-secret-value"),
        ("password: \"correct horse battery\"", "correct horse"),
        ("cus_NffrFeUfNV2Hib", "NffrFeUfNV2Hib"),
        ("0123456789abcdef0123456789abcdef0123456789abcdef", "0123456789abcdef0123"),
      ]
      for (secret, core) in secrets {
        let out = DiagRedactor.line("before \(secret) after")
        check(!out.contains(core) && out.hasPrefix("before ") && out.hasSuffix(" after"), "redact: keys and licences are dropped by pattern (\(secret.prefix(8))…)")
      }
      let email = DiagRedactor.line("sent to kenny@example.com via https://my.private-server.example/v1/x from 192.168.1.20")
      check(!email.contains("kenny@") && !email.contains("my.private-server") && !email.contains("192.168") && email.contains("<email>") && email.contains("<url>") && email.contains("<ip>"),
            "redact: e-mail addresses, other web addresses and IP addresses are dropped from log lines: \(email)")
      check(DiagRedactor.line("check https://justsayit-beta.justsayit.workers.dev/diag/report ok").contains("https://justsayit-beta.justsayit.workers.dev/diag/report"), "redact: our own address stays")
      let messy = DiagRedactor.line("a\nb\t\u{1B}[31mc\r\n" + String(repeating: "x", count: 900))
      check(!messy.contains("\n") && !messy.contains("\u{1B}") && messy.count <= DiagRedactor.maxLineChars, "redact: one line, no control characters, at most 400 characters")
      let free = DiagRedactor.freeText("first line\nsecond sk-abcdefghijklmnop1234 \(home)/x", max: 2000)
      check(free.contains("\n") && !free.contains("sk-abcdef") && !free.contains(home), "redact: free text keeps its line breaks but not keys or the home path")
      check(DiagRedactor.freeText(String(repeating: "é", count: 5000), max: 2000).count == 2000, "redact: free text is cut to the limit")
      check(DiagRedactor.line("version 0.5.7, macOS 26.1, Mac14,5, HTTP 429, step 3 of 5") == "version 0.5.7, macOS 26.1, Mac14,5, HTTP 429, step 3 of 5", "redact: ordinary lines are left alone")
    }

    // MARK: errors are named by type and code, never by their text
    do {
      let secretWords = "TOP SECRET DICTATED WORDS"
      let e1 = DiagErrorInfo.describe(EngineError.notReady(secretWords))
      let e2 = DiagErrorInfo.describe(CloudError.http(status: 429, message: secretWords))
      let e3 = DiagErrorInfo.describe(NSError(domain: "SomeDomain", code: -9, userInfo: [NSLocalizedDescriptionKey: secretWords]))
      let e4 = DiagErrorInfo.describe(URLError(.notConnectedToInternet))
      let e5 = DiagErrorInfo.describe(ModelError.httpStatus(404))
      check(e1.code == "notReady" && e1.domain.hasSuffix("EngineError"), "error info: an enum gives its case name, not what it carries")
      check(e2.code == "http-429", "error info: an HTTP status is kept")
      check(e3 == ("SomeDomain", "-9") && e4 == ("NSURLErrorDomain", "-1009") && e5.code == "httpStatus-404", "error info: an NSError gives its domain and number")
      check(![e1.domain, e1.code, e2.domain, e2.code, e3.domain, e3.code].contains { $0.contains("SECRET") }, "error info: the text of an error never appears")
      check(DiagErrorInfo.describe(CancellationError()).code == "cancelled", "error info: cancelling is named")
    }

    // MARK: the log file
    do {
      final class Clock: @unchecked Sendable { var t = Date(timeIntervalSince1970: 1_800_000_000) }
      let clock = Clock()
      let dir = tmp.appendingPathComponent("support", isDirectory: true)
      let file = dir.appendingPathComponent("diagnostics.log")
      let log = DiagnosticsLog(url: file, maxBytes: 60_000, mirrorToOSLog: false, now: { clock.t })
      for i in 0..<400 { log.info(.engine, "line number \(i) with some padding text so that the file fills up quickly") }
      log.error(.cloud, "request failed", error: CloudError.badResponse(secretWord))
      log.warn(.modelDownload, "path \(NSHomeDirectory())/Library/x key sk-abcdefghijklmnopqrstuv")
      log.flush()
      var st = stat()
      check(lstat(file.path, &st) == 0 && st.st_mode & 0o777 == 0o600, "log: the file is mode 0600")
      check(lstat(dir.path, &st) == 0 && st.st_mode & 0o777 == 0o700, "log: the folder is mode 0700")
      func size(_ p: String) -> Int { var s = stat(); return lstat(p, &s) == 0 ? Int(s.st_size) : 0 }
      check(size(file.path) + size(file.path + ".1") <= 60_000 + 600, "log: both files together stay under the cap (rotated)")
      check(fm.fileExists(atPath: file.path + ".1"), "log: a full file is rotated, not deleted")
      let tail = log.tail(200)
      check(tail.count == 200 && tail.last?.contains("sk-") == false && tail.last?.contains("model download") == true, "log: the tail is the last 200 lines, oldest first")
      check(tail.contains { $0.contains("line number 399 ") }, "log: the newest numbered line is in the tail")
      let pattern = try! NSRegularExpression(pattern: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z · (info|warn|error) · [a-z ]+ · .+$"#)
      check(tail.allSatisfy { pattern.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }, "log: lines look like `ISO time · level · area · message`")
      let all = ((try? String(contentsOf: file, encoding: .utf8)) ?? "") + ((try? String(contentsOf: URL(fileURLWithPath: file.path + ".1"), encoding: .utf8)) ?? "")
      check(!all.contains(secretWord) && !all.contains(NSHomeDirectory()) && !all.contains("sk-abcdefghijkl"), "log: error text, the home path and keys never reach the file")
      check(all.contains("CloudError.badResponse"), "log: an error is written as its type and code")

      // the same line again within 10 s is skipped; after that it is written
      let before = log.tail(1000).count
      log.warn(.hotkey, "same line"); log.warn(.hotkey, "same line"); log.flush()
      clock.t = clock.t.addingTimeInterval(30)
      log.warn(.hotkey, "same line"); log.flush()
      check(log.tail(1000).filter { $0.hasSuffix("same line") }.count == 2 && log.tail(1000).count >= min(before, 1000) - 5, "log: a repeat within 10 seconds is skipped")

      // only error level reaches the report queue
      final class Seen: @unchecked Sendable { var events: [DiagEvent] = []; var tailCount = 0 }
      let seen = Seen()
      log.setErrorHandler { e, tail in seen.events.append(e); seen.tailCount = tail().count }
      log.info(.app, "fine"); log.warn(.cloud, "meh"); log.error(.update, "update broke", error: NSError(domain: "SUSparkleErrorDomain", code: 4005))
      log.flush()
      check(seen.events.count == 1 && seen.events[0].signature == "update|SUSparkleErrorDomain|4005" && seen.tailCount > 0, "log: only errors go to the report queue, with a signature from area, type and code")
      log.setErrorHandler(nil)

      // a symlink where the log should be is never written through
      let target = tmp.appendingPathComponent("target.txt")
      let link = tmp.appendingPathComponent("link.log")
      try? fm.createSymbolicLink(at: link, withDestinationURL: target)
      let linked = DiagnosticsLog(url: link, mirrorToOSLog: false)
      linked.error(.engine, "should not be written"); linked.flush()
      check(!fm.fileExists(atPath: target.path), "log: a symlink in the way is not followed")

      // not attached = nothing on disk; attach writes what was kept in memory
      let mem = DiagnosticsLog(url: nil, mirrorToOSLog: false)
      let memFile = tmp.appendingPathComponent("late/diagnostics.log")
      mem.info(.app, "early line")
      check(mem.tail(5).count == 1 && !fm.fileExists(atPath: memFile.path), "log: before attach, lines stay in memory and nothing is written")
      mem.attach(url: memFile)
      mem.info(.app, "later line"); mem.flush()
      check(((try? String(contentsOf: memFile, encoding: .utf8)) ?? "").contains("early line") && mem.tail(5).count == 2, "log: attach writes the earlier lines first")
      check(DiagnosticsLog.shared.fileURL == nil, "log: the shared log is not attached by the checks")
    }

    // MARK: the setting: off, on for members, the person's choice wins
    do {
      let d = UserDefaults(suiteName: suiteName + ".prefs")!
      defer { d.removePersistentDomain(forName: suiteName + ".prefs") }
      let p = DiagPrefs(defaults: d)
      check(p.explicit == nil && !p.effective(isMember: false) && p.effective(isMember: true), "setting: off for everyone else, on for Improvement Program members")
      p.set(false)
      check(p.explicit == false && !p.effective(isMember: true), "setting: a member who turned it off stays off")
      p.set(true)
      check(p.effective(isMember: false) && p.effective(isMember: true), "setting: anyone can turn it on")
    }

    // MARK: what a report holds
    let env = DiagEnvironment(appVersion: "0.5.7", os: "macOS 26.1", model: "Mac14,5", plan: "free")
    let day0 = Date(timeIntervalSince1970: 1_800_000_000)
    do {
      let lines = (0..<300).map { "2026-12-09T08:30:00Z · info · engine · line \($0)" } + ["2026-12-09T08:31:00Z · error · cloud · open \(NSHomeDirectory())/x with sk-abcdefghijklmnopqrstuv"]
      let r = DiagBuild.report(kind: .user, message: "it broke at \(NSHomeDirectory())/Documents, key sk-abcdefghijklmnop1234", area: "user", at: day0,
                               email: " me@example.com ", log: lines, env: env)
      let obj = (try? JSONSerialization.jsonObject(with: DiagWire.encode(r))) as? [String: Any] ?? [:]
      let allowed: Set<String> = ["kind", "appVersion", "os", "model", "plan", "message", "log", "area", "domain", "code", "at", "email"]
      check(Set(obj.keys).isSubset(of: allowed), "report: only the allowed fields: \(Set(obj.keys).subtracting(allowed))")
      let forbidden = ["text", "rawText", "finalText", "audio", "app", "bundleId", "computerName", "hostName", "note", "participant", "token", "licence", "key", "path", "history"]
      check(forbidden.allSatisfy { obj[$0] == nil }, "report: no field for dictated text, audio, keys, licences, the app in use or a computer name")
      check(r.log.split(separator: "\n").count == 200 && r.log.contains("line 299") && !r.log.contains("line 99 "), "report: the last 200 lines of the log")
      check(!r.log.contains(NSHomeDirectory()) && !r.log.contains("sk-abcdefghijkl") && !r.message.contains(NSHomeDirectory()) && !r.message.contains("sk-abcdef"), "report: the home path and keys are removed from the message and the log")
      check(r.email == "me@example.com" && r.kind == "user" && r.plan == "free" && r.appVersion == "0.5.7" && r.model == "Mac14,5", "report: the fields are the ones given")
      let big = DiagBuild.report(kind: .error, message: String(repeating: "m", count: 5000), at: day0, email: "me@example.com",
                                 log: (0..<200).map { _ in String(repeating: "y", count: 399) }, env: env)
      check(big.message.count == 2000 && big.log.utf8.count <= 200_000 && big.email == nil, "report: message at most 2,000 characters, log at most 200 KB, no e-mail on an automatic report")
      check(DiagBuild.validEmail("a@b.co") == "a@b.co" && DiagBuild.validEmail("a b@c.com") == nil && DiagBuild.validEmail("nobody") == nil
            && DiagBuild.validEmail("a@b") == nil && DiagBuild.validEmail("") == nil && DiagBuild.validEmail(nil) == nil, "report: the e-mail address is checked")
      check(DiagBuild.report(kind: .user, message: "x", at: day0, email: "not an email", log: [], env: env).email == nil, "report: a bad address is dropped, not sent")
      let model = DiagEnvironment.hardwareModel()
      check(model == "Mac" || model.range(of: #"^[A-Za-z]+\d+,\d+$"#, options: .regularExpression) != nil, "report: the Mac model is a hardware id (\(model))")
      check(!DiagEnvironment.current(appVersion: "1", plan: "free").os.isEmpty && DiagEnvironment.current(appVersion: "1", plan: "free").os.hasPrefix("macOS "), "report: macOS version")
      // the preview is the body, byte for byte
      let req = DiagWire.request(base: "https://diag.test", report: r, token: "tok")
      check(req.map { String(decoding: $0.httpBody ?? Data(), as: UTF8.self) } == DiagWire.preview(r), "report: what the sheet shows is exactly what is sent")
      check(req?.value(forHTTPHeaderField: "Authorization") == "Bearer tok" && req?.httpMethod == "POST" && req?.url?.path == "/diag/report"
            && req?.value(forHTTPHeaderField: "Content-Type") == "application/json", "wire: POST /diag/report, JSON, Bearer for a member")
      check(DiagWire.request(base: "https://diag.test", report: r, token: nil)?.value(forHTTPHeaderField: "Authorization") == nil, "wire: no Authorization without a token")
      check(DiagWire.request(base: "http://diag.test", report: r, token: nil) == nil && DiagWire.request(base: "https://u:p@diag.test", report: r, token: nil) == nil, "wire: only https, no user name in the address")
    }

    // MARK: the queue: 10 a day, one per signature, retry, persistence, never during a dictation
    do {
      final class Clock: @unchecked Sendable { var t = Date(timeIntervalSince1970: 1_800_000_000) }
      let clock = Clock()
      let on = DiagFlag(true), busy = DiagFlag(false), token = DiagFlag<String?>(nil)
      let base = "https://diag.test"
      let qfile = tmp.appendingPathComponent("queue/diag-queue.json")
      let store = DiagQueueStore(url: qfile)
      let reporter = DiagReporter(store: store, client: DiagClient(baseURL: base, session: ImproveMockProtocol.session()),
                                  enabled: { on.value }, busy: { busy.value }, token: { token.value }, environment: { env }, now: { clock.t })
      let status = DiagFlag(200), headers = DiagFlag<[String: String]>([:])
      ImproveMockProtocol.reset { seen in
        guard seen.path == "/diag/report" else { return nil }
        let s = status.value
        return s == 0 ? nil : (s, #"{"ok":true}"#, headers.value)
      }
      func sendRequests() -> [ImproveMockProtocol.Seen] { ImproveMockProtocol.seen.filter { $0.path == "/diag/report" } }
      func submit(_ sig: String, kind: DiagKind = .error) -> Bool {
        reporter.submit(kind: kind, signature: sig, message: "boom \(sig)", area: "engine", domain: "D", code: "c", logTail: { ["2026-12-09T08:30:00Z · error · engine · boom"] })
      }
      func runDue() -> DiagOutcome? { await_("run the sender") { await reporter.runDue() } }

      check(submit("a") && !submit("a"), "queue: the same signature is queued once")
      check(runDue() == .idle && sendRequests().count == 1, "queue: a queued report is sent")
      let first = sendRequests().first
      let body = (try? JSONSerialization.jsonObject(with: first?.body ?? Data())) as? [String: Any]
      check(first?.method == "POST" && first?.contentType == "application/json" && first?.authorization == nil && body?["kind"] as? String == "error"
            && body?["log"] as? String == "2026-12-09T08:30:00Z · error · engine · boom", "queue: POST /diag/report as JSON, no Authorization for a non-member")
      check(store.snapshot.pending.isEmpty && !submit("a"), "queue: after it is sent, the same problem is still not reported again today")

      token.value = "member-token"
      _ = submit("b")
      _ = runDue()
      check(sendRequests().last?.authorization == "Bearer member-token", "queue: a member's reports carry the Bearer token")
      token.value = nil

      // switched off: not queued, and what was queued is dropped, not sent
      on.value = false
      check(!submit("off1"), "queue: nothing is queued while automatic reports are off")
      on.value = true
      _ = submit("off2")
      on.value = false
      let n = sendRequests().count
      check(runDue() == .idle && sendRequests().count == n && store.snapshot.pending.isEmpty, "queue: turning it off drops what was waiting, nothing is sent")
      on.value = true

      // 10 a day
      let accepted = (0..<14).filter { submit("flood\($0)") }.count
      check(accepted > 0 && accepted < 14 && store.snapshot.count == DiagReporter.maxPerDay, "queue: at most \(DiagReporter.maxPerDay) a day (counted \(store.snapshot.count))")
      _ = runDue()
      clock.t = clock.t.addingTimeInterval(86_400 + 60)
      check(submit("flood0") && submit("fresh"), "queue: the next day the same problem may be reported again")
      _ = runDue()

      // retry with back-off
      status.value = 503
      _ = submit("retry")
      let before = sendRequests().count
      let waiting = runDue()
      check(sendRequests().count == before + 1 && store.snapshot.pending.first?.tries == 1, "queue: a failed send stays queued")
      if case .waiting(let until)? = waiting { check(until.timeIntervalSince(clock.t) >= 30, "queue: it waits at least 30 seconds") } else { fails.append("diag: queue: expected waiting after a 503") }
      _ = runDue()
      check(sendRequests().count == before + 1, "queue: nothing is sent again before the wait is over")
      status.value = 200
      clock.t = clock.t.addingTimeInterval(120)
      _ = runDue()
      check(store.snapshot.pending.isEmpty && sendRequests().count == before + 2, "queue: it goes through after the wait")
      status.value = 429; headers.value = ["Retry-After": "300"]
      _ = submit("limited")
      if case .waiting(let until)? = runDue() { check(until.timeIntervalSince(clock.t) >= 300, "queue: a 429 waits as long as the server says") } else { fails.append("diag: queue: expected waiting after a 429") }
      headers.value = [:]; status.value = 400
      clock.t = clock.t.addingTimeInterval(4000)
      _ = runDue()
      check(store.snapshot.pending.isEmpty, "queue: a report the server will never take (400) is dropped")
      status.value = 0   // offline
      _ = submit("offline")
      _ = runDue()
      check(store.snapshot.pending.count == 1, "queue: offline keeps it for later")
      status.value = 200
      clock.t = clock.t.addingTimeInterval(4000)

      // never during a dictation
      busy.value = true
      let b0 = sendRequests().count
      let w = runDue()
      if case .waiting? = w { check(sendRequests().count == b0 && store.snapshot.pending.count == 1, "queue: nothing is sent while a dictation is going on") } else { fails.append("diag: queue: expected waiting while busy") }
      busy.value = false
      clock.t = clock.t.addingTimeInterval(60)
      _ = runDue()
      check(store.snapshot.pending.isEmpty, "queue: it is sent once the dictation is over")

      // persistence
      _ = submit("persist-\(UUID().uuidString)")
      store.flush()
      var st = stat()
      check(lstat(qfile.path, &st) == 0 && st.st_mode & 0o777 == 0o600, "queue: the file is mode 0600")
      let again = DiagQueueStore(url: qfile)
      check(again.snapshot.pending.count == 1 && again.snapshot.count == store.snapshot.count && again.snapshot.signatures == store.snapshot.signatures
            && again.snapshot.pending.first?.report.kind == "error", "queue: pending reports, today's count and signatures survive a restart")
      try? "not json".write(to: qfile, atomically: true, encoding: .utf8)
      check(DiagQueueStore(url: qfile).snapshot == DiagQueueState(), "queue: an unreadable file starts empty")
      check(await_("client") { await DiagClient(baseURL: "http://insecure.test").send(DiagBuild.report(kind: .error, message: "x", at: day0, log: [], env: env), token: nil) } == .insecure, "queue: nothing is sent to a non-https address")
    }

    // MARK: did the last run end cleanly
    do {
      let f = tmp.appendingPathComponent("exit/exit-state.json")
      check(ExitMarker(url: f).begin(version: "1.0") == nil, "exit mark: the first launch has no previous run")
      let m2 = ExitMarker(url: f)
      let p2 = m2.begin(version: "1.1", now: day0)
      check(p2 == ExitMarker.Previous(version: "1.0", startedAt: p2?.startedAt, cleanExit: false), "exit mark: a run that never said it quit is reported as unclean")
      m2.markClean()
      let m3 = ExitMarker(url: f)
      check(m3.begin(version: "1.2") == ExitMarker.Previous(version: "1.1", startedAt: day0, cleanExit: true), "exit mark: a normal quit is remembered")
      var st = stat()
      check(lstat(f.path, &st) == 0 && st.st_mode & 0o777 == 0o600, "exit mark: the file is mode 0600")
      let mem = ExitMarker(url: nil)
      check(mem.begin(version: "x") == nil, "exit mark: without a file nothing is read or written")
    }

    // MARK: a crash, in words
    do {
      let json = #"{"callStacks":[{"threadAttributed":true,"callStackRootFrames":[{"binaryName":"dyld","offsetIntoBinaryTextSegment":100,"subFrames":[{"binaryName":"JustSayIt","offsetIntoBinaryTextSegment":4242,"subFrames":[{"binaryName":"libsystem_kernel.dylib","offsetIntoBinaryTextSegment":9}]}]}]}],"callStackPerThread":true}"#
      let frames = DiagCrash.frames(fromCallStackJSON: Data(json.utf8))
      check(frames == ["#0 libsystem_kernel.dylib +9", "#1 JustSayIt +4242", "#2 dyld +100"], "crash: frames, the crash site first: \(frames)")
      check(DiagCrash.frames(fromCallStackJSON: Data("nope".utf8)).isEmpty, "crash: an unreadable call stack gives no frames")
      let s = DiagCrash.summary(exceptionType: 1, exceptionCode: 2, signal: 11, terminationReason: "Namespace SIGNAL, Code 11", appVersion: "0.5.7", frames: frames)
      check(s.code == "EXC_BAD_ACCESS/SIGSEGV" && s.message.contains("Version 0.5.7") && s.message.contains("#1 JustSayIt +4242") && s.signature.hasPrefix("app|crash|EXC_BAD_ACCESS/SIGSEGV|"), "crash: the summary names the exception, signal and frames")
      let r = DiagBuild.report(kind: .crash, message: s.message, area: "app", domain: "MetricKit.crash", code: s.code, at: day0, email: "me@example.com", log: [], env: env)
      check(r.kind == "crash" && r.email == nil && r.message.count <= 2000, "crash: a crash report is an automatic report (no e-mail)")
    }

    // MARK: the center: held until membership is known, member default, the person's choice
    do {
      let base = "https://diag.test"
      func makeCenter(joined: Bool, known: Bool, choice: Bool?) -> (DiagnosticsCenter, DiagQueueStore, CurrentValueSubject<(known: Bool, joined: Bool), Never>) {
        let name = suiteName + ".center.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        if let choice { DiagPrefs(defaults: d).set(choice) }
        let subject = CurrentValueSubject<(known: Bool, joined: Bool), Never>((known: known, joined: joined))
        let store = DiagQueueStore(url: nil)
        let c = DiagnosticsCenter.make(log: DiagnosticsLog(url: nil, mirrorToOSLog: false), prefs: DiagPrefs(defaults: d), store: store,
                                       client: DiagClient(baseURL: base, session: ImproveMockProtocol.session()), credentials: PreviewImproveCredentials(),
                                       environment: { env }, exitMarker: ExitMarker(url: nil), live: false, membership: subject.eraseToAnyPublisher())
        return (c, store, subject)
      }
      func crash(_ sig: String) -> DiagPending {
        DiagPending(kind: .crash, signature: sig, message: "crashed", area: "app", domain: "MetricKit.crash", code: "EXC", appVersion: "0.5.6", at: day0, tail: ["line"])
      }

      let (member, mStore, mSubject) = makeCenter(joined: false, known: false, choice: nil)   // while loading, `joined` is still false
      spin()
      member.accept(crash("c1"))
      check(mStore.snapshot.pending.isEmpty && !member.autoEnabled, "center: a crash is held while it is not known whether this Mac is in the program")
      mSubject.send((known: true, joined: true))
      spin()
      check(member.autoEnabled && member.isMember && !member.hasChoice && mStore.snapshot.pending.count == 1 && mStore.snapshot.pending[0].report.appVersion == "0.5.6" && mStore.snapshot.pending[0].report.kind == "crash",
            "center: for a member it is on by default, the held crash is queued with the version that crashed")
      member.accept(crash("c2"))
      check(mStore.snapshot.pending.count == 2, "center: once known, a crash is queued straight away")

      let (other, oStore, oSubject) = makeCenter(joined: false, known: false, choice: nil)
      other.accept(crash("c1"))
      oSubject.send((known: true, joined: false))
      spin()
      check(!other.autoEnabled && oStore.snapshot.pending.isEmpty, "center: for everyone else it is off and the held crash is dropped")
      other.accept(crash("c2"))
      check(oStore.snapshot.pending.isEmpty, "center: nothing is queued while it is off")
      other.setAuto(true)
      other.accept(crash("c3"))
      check(other.autoEnabled && other.hasChoice && oStore.snapshot.pending.count == 1, "center: anyone can turn it on")
      other.setAuto(false)
      other.accept(crash("c4"))
      check(!other.autoEnabled && oStore.snapshot.pending.count == 1, "center: and off again")

      let (declined, dStore, _) = makeCenter(joined: true, known: true, choice: false)
      spin()
      declined.accept(crash("c1"))
      check(!declined.autoEnabled && declined.hasChoice && dStore.snapshot.pending.isEmpty, "center: a member who turned it off stays off")

      let (left, _, lSubject) = makeCenter(joined: true, known: true, choice: nil)
      spin()
      check(left.autoEnabled, "center: member, no choice: on")
      lSubject.send((known: true, joined: false))
      spin()
      check(!left.autoEnabled, "center: leaving the program turns the default off again")

      // the user report: its preview is what send() would post, and the preview center never reaches the network
      let (c, _, _) = makeCenter(joined: false, known: true, choice: nil)
      let rep = c.makeUserReport(text: "  it stopped  ", email: "", log: ["a", "b"])
      check(rep.kind == "user" && rep.message == "it stopped" && rep.email == nil && rep.log == "a\nb" && rep.area == "user", "center: a user report holds what was written and no e-mail unless one was typed")
      check(c.makeUserReport(text: "   ", email: "", log: []).message == "(no description)", "center: an empty description is marked as such")
      let postsBefore = ImproveMockProtocol.seen.filter { $0.path == "/diag/report" }.count
      check(await_("preview send") { await c.send(rep) } == .sent && ImproveMockProtocol.seen.filter { $0.path == "/diag/report" }.count == postsBefore, "center: a center that is not live does not send")
    }

    return fails
  }

  private static let secretWord = "TOP SECRET DICTATED WORDS"
}
