import Foundation

// Crash and error reports, Mac side. Full description: docs/diagnostics.md.
//
// What a report holds (and all it holds): the app version, macOS version, Mac model (the hardware id, never the computer's name),
// the plan (free / byok / cloud), the error's type and code, a short message, a time, and the last 200 lines of the app's own
// diagnostic log (`DiagnosticsLog`). A report made by the person ("Report a problem…") also holds what they wrote and, only if
// they typed one, an e-mail address. There is no field for dictated text, audio, keys, licences, file paths with a user name or
// the app being typed into, and `DiagRedactor` runs over the message and every log line before anything is built.
//
// Server contract (base URL `LicenseService.baseURL`, beta/cf/src/diag.js):
//   POST /diag/report   JSON {kind, appVersion, os, model, plan, message, log, area?, domain?, code?, at?, email?}
//                       optional `Authorization: Bearer <improve token>` for Improvement Program members
//                       -> 200 {ok:true} | 400 | 413 | 429 | 503

public enum DiagKind: String, Sendable { case crash, error, user }

public struct DiagReport: Codable, Equatable, Sendable {
  public var kind: String
  public var appVersion: String
  /// "macOS 26.1"
  public var os: String
  /// Hardware id such as "Mac14,5".
  public var model: String
  /// free, byok or cloud
  public var plan: String
  public var message: String
  /// The last lines of the diagnostic log, one per line.
  public var log: String
  public var area: String?
  public var domain: String?
  public var code: String?
  /// ISO 8601: when it happened.
  public var at: String?
  /// Only on a report the person wrote, and only if they typed one.
  public var email: String?
}

public struct DiagEnvironment: Equatable, Sendable {
  public var appVersion: String
  public var os: String
  public var model: String
  public var plan: String

  public init(appVersion: String, os: String, model: String, plan: String) {
    self.appVersion = appVersion; self.os = os; self.model = model; self.plan = plan
  }

  /// This Mac now. `plan`: free, byok or cloud.
  public static func current(appVersion: String, plan: String) -> DiagEnvironment {
    let v = ProcessInfo.processInfo.operatingSystemVersion
    let os = "macOS \(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : "")
    return DiagEnvironment(appVersion: appVersion, os: os, model: hardwareModel(), plan: plan)
  }

  /// "Mac14,5": the model identifier, never the computer's own name.
  public static func hardwareModel() -> String {
    var size = 0
    sysctlbyname("hw.model", nil, &size, nil, 0)
    guard size > 1 else { return "Mac" }
    var buf = [CChar](repeating: 0, count: size)
    sysctlbyname("hw.model", &buf, &size, nil, 0)
    return String(cString: buf)
  }
}

public enum DiagBuild {
  public static let maxMessageChars = 2000
  public static let maxLogBytes = 200_000
  public static let maxLogLines = 200

  /// Builds a report: every text goes through the redactor, the message is cut to 2,000 characters and the log to the last 200
  /// lines (and 200 KB).
  public static func report(kind: DiagKind, message: String, area: String? = nil, domain: String? = nil, code: String? = nil,
                            at: Date, email: String? = nil, log: [String], env: DiagEnvironment) -> DiagReport {
    var lines = log.suffix(maxLogLines).map { DiagRedactor.line($0) }.filter { !$0.isEmpty }
    var bytes = lines.reduce(0) { $0 + $1.utf8.count + 1 }
    while bytes > maxLogBytes, !lines.isEmpty { bytes -= lines.removeFirst().utf8.count + 1 }
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime]
    return DiagReport(
      kind: kind.rawValue, appVersion: DiagRedactor.oneLine(env.appVersion, max: 40), os: DiagRedactor.oneLine(env.os, max: 80),
      model: DiagRedactor.oneLine(env.model, max: 40), plan: env.plan,
      message: DiagRedactor.freeText(message, max: maxMessageChars), log: lines.joined(separator: "\n"),
      area: area.map { DiagRedactor.oneLine($0, max: 40) }, domain: domain.map { DiagRedactor.line($0) }, code: code.map { DiagRedactor.line($0) },
      at: iso.string(from: at), email: kind == .user ? validEmail(email) : nil)
  }

  /// The address when it looks like one (`name@host.tld`), else nil.
  public static func validEmail(_ raw: String?) -> String? {
    guard let t = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty, t.count <= 254 else { return nil }
    let parts = t.split(separator: "@", omittingEmptySubsequences: false)
    guard parts.count == 2, !parts[0].isEmpty, parts[0].count <= 64, !t.contains(where: { $0.isWhitespace || "<>\",;".contains($0) }),
          let dot = parts[1].lastIndex(of: "."), dot != parts[1].startIndex, parts[1].distance(from: dot, to: parts[1].endIndex) > 2 else { return nil }
    return t
  }
}

// MARK: - the wire

public enum DiagWire {
  /// The JSON exactly as it is sent and as the report sheet shows it: sorted keys, indented.
  public static func encode(_ r: DiagReport) -> Data {
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return (try? enc.encode(r)) ?? Data("{}".utf8)
  }

  public static func preview(_ r: DiagReport) -> String { String(decoding: encode(r), as: UTF8.self) }

  public static func request(base: String, report: DiagReport, token: String?) -> URLRequest? {
    guard let u = ImproveWire.url(base: base, path: "/diag/report") else { return nil }
    var r = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
    r.httpMethod = "POST"
    r.setValue("application/json", forHTTPHeaderField: "Content-Type")
    if let token, !token.isEmpty { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
    r.httpBody = encode(report)
    return r
  }
}

/// The HTTP call. https only; the answer comes back as an `ImproveHTTP`, nothing throws.
public struct DiagClient: Sendable {
  public var baseURL: String
  public var session: URLSession

  public init(baseURL: String = LicenseService.baseURL, session: URLSession = ImproveClient.makeSession()) {
    self.baseURL = baseURL
    self.session = session
  }

  public func send(_ report: DiagReport, token: String?) async -> ImproveHTTP {
    guard let request = DiagWire.request(base: baseURL, report: report, token: token) else { return .insecure }
    do {
      let (data, response) = try await session.data(for: request)
      guard let http = response as? HTTPURLResponse else { return .server(0) }
      return ImproveWire.classify(status: http.statusCode, data: data, retryAfter: http.value(forHTTPHeaderField: "Retry-After"))
    } catch {
      if (error as? URLError)?.code == .timedOut { return .network("timed out") }
      if (error as? URLError)?.code == .notConnectedToInternet { return .network("offline") }
      return .network("no answer")
    }
  }
}

// MARK: - the saved queue

public struct DiagQueued: Codable, Equatable, Sendable {
  public var id: String
  public var signature: String
  public var report: DiagReport
  public var enqueued: Date
  public var notBefore: Date
  public var tries: Int
}

public struct DiagQueueState: Codable, Equatable, Sendable {
  public var version = 1
  public var pending: [DiagQueued] = []
  /// `yyyy-MM-dd` (UTC) of the counters below.
  public var day = ""
  /// Reports queued today (sent or still waiting).
  public var count = 0
  /// Signatures queued today: the same problem is not reported twice in a day.
  public var signatures: [String] = []

  public init() {}

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
    pending = try c.decodeIfPresent([DiagQueued].self, forKey: .pending) ?? []
    day = try c.decodeIfPresent(String.self, forKey: .day) ?? ""
    count = try c.decodeIfPresent(Int.self, forKey: .count) ?? 0
    signatures = try c.decodeIfPresent([String].self, forKey: .signatures) ?? []
  }
}

/// The queue in a file of mode 0600 in the support folder (nil url = memory only: previews and checks). Writes run on a
/// background queue; `flush()` waits for them. Safe to use from any thread.
public final class DiagQueueStore: @unchecked Sendable {
  public static let maxFileBytes = 4 << 20
  public static var defaultURL: URL { JSIPaths.supportDirectory.appendingPathComponent("diag-queue.json") }

  private let url: URL?
  private let lock = NSLock()
  private var state = DiagQueueState()
  private let queue = DispatchQueue(label: "JustSayIt.diag.store", qos: .utility)

  public init(url: URL?) {
    self.url = url
    if let url, let data = DiagFile.read(url, maxBytes: Self.maxFileBytes) {
      let dec = JSONDecoder()
      dec.dateDecodingStrategy = .iso8601
      if let s = try? dec.decode(DiagQueueState.self, from: data) { state = s }
    }
  }

  public var snapshot: DiagQueueState { lock.lock(); defer { lock.unlock() }; return state }

  @discardableResult
  public func mutate<T>(_ body: (inout DiagQueueState) -> T) -> T {
    lock.lock()
    let r = body(&state)
    let snap = state
    lock.unlock()
    write(snap)
    return r
  }

  public func flush() { queue.sync {} }

  private func write(_ snap: DiagQueueState) {
    guard let url else { return }
    queue.async {
      if snap == DiagQueueState() { unlink(url.path); return }
      let enc = JSONEncoder()
      enc.dateEncodingStrategy = .iso8601
      guard let data = try? enc.encode(snap) else { return }
      try? DiagFile.writeAtomic(data, to: url)
    }
  }
}

// MARK: - the setting

/// "Send crash and error reports automatically". Off for everyone, on by default for Improvement Program members, and the
/// person's own choice always wins. Nothing saved = no choice made yet.
public struct DiagPrefs {
  public static let key = "diagAutoReports"
  private let defaults: UserDefaults

  /// Pass an isolated suite in checks: never `UserDefaults.standard` there.
  public init(defaults: UserDefaults) { self.defaults = defaults }

  /// What the person chose, nil if they never did.
  public var explicit: Bool? { defaults.object(forKey: Self.key) == nil ? nil : defaults.bool(forKey: Self.key) }

  public func effective(isMember: Bool) -> Bool { explicit ?? isMember }

  public func set(_ on: Bool) { defaults.set(on, forKey: Self.key) }
}

// MARK: - the sender

public enum DiagOutcome: Equatable, Sendable {
  case idle
  /// Something is queued and not due yet (or a send failed): ask again at this time.
  case waiting(until: Date)
}

/// Queues crash and error reports and sends them in the background: at most 10 a day, one per error signature a day, retried
/// with back-off, never while a dictation is going on, and never any UI. Everything is read through closures, so it knows
/// nothing about the app and the checks run it against a URLProtocol mock and temporary files.
public final class DiagReporter: @unchecked Sendable {
  public static let maxPerDay = 10
  public static let maxPending = 20
  public static let maxTries = 8
  public static let maxAge: TimeInterval = 3 * 86_400

  private let store: DiagQueueStore
  private let client: DiagClient
  private let enabled: @Sendable () -> Bool
  private let busy: @Sendable () async -> Bool
  private let token: @Sendable () -> String?
  private let environment: @Sendable () -> DiagEnvironment
  private let now: @Sendable () -> Date
  private let runLock = NSLock()
  private var running = false

  /// `enabled`: automatic reports are on (the setting, or a member's default). `busy`: a dictation is in progress.
  /// `token`: the Improvement Program token of a member (read off the main thread), nil for everyone else.
  public init(store: DiagQueueStore, client: DiagClient, enabled: @escaping @Sendable () -> Bool, busy: @escaping @Sendable () async -> Bool = { false },
              token: @escaping @Sendable () -> String? = { nil }, environment: @escaping @Sendable () -> DiagEnvironment, now: @escaping @Sendable () -> Date = { Date() }) {
    self.store = store; self.client = client; self.enabled = enabled; self.busy = busy
    self.token = token; self.environment = environment; self.now = now
  }

  public var pendingCount: Int { store.snapshot.pending.count }

  static func dayKey(_ d: Date) -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withFullDate]
    return f.string(from: d)
  }

  /// Queues one report. False (and nothing kept) when automatic reports are off, when this signature was already queued today,
  /// or when today's 10 are used. `appVersion`: the version that crashed, when it is not the one running now.
  @discardableResult
  public func submit(kind: DiagKind, signature: String, message: String, area: String?, domain: String?, code: String?, appVersion: String? = nil,
                     at: Date? = nil, logTail: () -> [String]) -> Bool {
    guard enabled() else { return false }
    let t = now()
    let today = Self.dayKey(t)
    func allowed(_ s: DiagQueueState) -> Bool {
      let counted = s.day == today ? s.count : 0
      let seen = s.day == today ? s.signatures : []
      return counted < Self.maxPerDay && !seen.contains(signature) && !s.pending.contains { $0.signature == signature }
    }
    guard allowed(store.snapshot) else { return false }
    var env = environment()
    if let appVersion { env.appVersion = appVersion }
    let report = DiagBuild.report(kind: kind, message: message, area: area, domain: domain, code: code, at: at ?? t, log: logTail(), env: env)
    return store.mutate { s in
      guard allowed(s) else { return false }
      if s.day != today { s.day = today; s.count = 0; s.signatures = [] }
      s.count += 1
      s.signatures.append(signature)
      s.pending.append(DiagQueued(id: UUID().uuidString.lowercased(), signature: signature, report: report, enqueued: t, notBefore: t, tries: 0))
      if s.pending.count > Self.maxPending { s.pending.removeFirst(s.pending.count - Self.maxPending) }
      return true
    }
  }

  private func beginRun() -> Bool {
    runLock.lock(); defer { runLock.unlock() }
    if running { return false }
    running = true
    return true
  }
  private func endRun() { runLock.lock(); running = false; runLock.unlock() }

  /// Sends what is due, one at a time. Never throws. Not re-entrant: a second call while one runs returns `.idle`.
  public func runDue() async -> DiagOutcome {
    guard beginRun() else { return .idle }
    defer { endRun() }

    var steps = 0
    while steps < 50 {
      steps += 1
      guard enabled() else {   // switched off since they were queued: they are not sent, and not kept
        if !store.snapshot.pending.isEmpty { store.mutate { $0.pending = [] } }
        return .idle
      }
      let t = now()
      store.mutate { s in s.pending.removeAll { t.timeIntervalSince($0.enqueued) > Self.maxAge } }
      let snap = store.snapshot
      guard !snap.pending.isEmpty else { return .idle }
      guard let entry = snap.pending.first(where: { $0.notBefore <= t }) else {
        return .waiting(until: snap.pending.map(\.notBefore).min() ?? t.addingTimeInterval(60))
      }
      if await busy() { return .waiting(until: t.addingTimeInterval(20)) }
      guard enabled() else { continue }
      let result = await client.send(entry.report, token: token())
      switch result {
      case .ok, .rejected, .tooLarge, .badCode, .unauthorized, .gone:   // sent, or the server will never take it
        store.mutate { s in s.pending.removeAll { $0.id == entry.id } }
      case .rateLimited(let after):
        let until = t.addingTimeInterval(max(after ?? 0, ImproveWire.backoff(tries: entry.tries)))
        store.mutate { s in for i in s.pending.indices { s.pending[i].notBefore = max(s.pending[i].notBefore, until) } }
        return .waiting(until: until)
      case .server, .network, .insecure:
        let tries = entry.tries + 1
        let until = t.addingTimeInterval(ImproveWire.backoff(tries: entry.tries))
        store.mutate { s in
          guard let i = s.pending.firstIndex(where: { $0.id == entry.id }) else { return }
          if tries >= Self.maxTries { s.pending.remove(at: i) } else { s.pending[i].tries = tries; s.pending[i].notBefore = until }
        }
        return .waiting(until: until)
      }
    }
    return .idle
  }
}

// MARK: - did the last run end cleanly

/// A small file that says whether the last run ended with a normal quit. `begin` reads what the last run left and marks this one
/// as running; `markClean` (at a normal quit) flips it. A run that crashed, was killed or lost power leaves "running" behind.
public final class ExitMarker: @unchecked Sendable {
  public struct Previous: Equatable, Sendable {
    public var version: String
    public var startedAt: Date?
    public var cleanExit: Bool
    public init(version: String, startedAt: Date?, cleanExit: Bool) { self.version = version; self.startedAt = startedAt; self.cleanExit = cleanExit }
  }
  private struct File: Codable { var version: String; var startedAt: Date; var cleanExit: Bool }

  public static var defaultURL: URL { JSIPaths.supportDirectory.appendingPathComponent("exit-state.json") }
  private let url: URL?
  private let lock = NSLock()
  private var current: File?

  public init(url: URL?) { self.url = url }

  /// What the previous run left (nil on the first ever launch), then marks this run as started and not yet cleanly ended.
  @discardableResult
  public func begin(version: String, now: Date = Date()) -> Previous? {
    var previous: Previous?
    if let url, let data = DiagFile.read(url, maxBytes: 4096) {
      let dec = JSONDecoder()
      dec.dateDecodingStrategy = .iso8601
      if let f = try? dec.decode(File.self, from: data) { previous = Previous(version: f.version, startedAt: f.startedAt, cleanExit: f.cleanExit) }
    }
    lock.lock(); current = File(version: version, startedAt: now, cleanExit: false); let f = current!; lock.unlock()
    save(f)
    return previous
  }

  /// Written before the process leaves, so it is synchronous.
  public func markClean() {
    lock.lock(); guard var f = current else { lock.unlock(); return }; f.cleanExit = true; current = f; lock.unlock()
    save(f)
  }

  private func save(_ f: File) {
    guard let url else { return }
    let enc = JSONEncoder()
    enc.dateEncodingStrategy = .iso8601
    if let data = try? enc.encode(f) { try? DiagFile.writeAtomic(data, to: url) }
  }
}

// MARK: - a crash, in words

/// Turns the facts MetricKit gives about a crash into a short message, a code and the top frames. Pure, so it is checked without
/// a crash.
public enum DiagCrash {
  public static func exceptionName(_ t: Int?) -> String {
    switch t {
    case 1: return "EXC_BAD_ACCESS"
    case 2: return "EXC_BAD_INSTRUCTION"
    case 3: return "EXC_ARITHMETIC"
    case 4: return "EXC_EMULATION"
    case 5: return "EXC_SOFTWARE"
    case 6: return "EXC_BREAKPOINT"
    case 7: return "EXC_SYSCALL"
    case 8: return "EXC_MACH_SYSCALL"
    case 9: return "EXC_RPC_ALERT"
    case 10: return "EXC_CRASH"
    case 11: return "EXC_RESOURCE"
    case 12: return "EXC_GUARD"
    case .some(let n): return "EXC_\(n)"
    case nil: return "EXC_UNKNOWN"
    }
  }

  public static func signalName(_ s: Int?) -> String {
    switch s {
    case 4: return "SIGILL"
    case 5: return "SIGTRAP"
    case 6: return "SIGABRT"
    case 8: return "SIGFPE"
    case 9: return "SIGKILL"
    case 10: return "SIGBUS"
    case 11: return "SIGSEGV"
    case 13: return "SIGPIPE"
    case .some(let n): return "SIG\(n)"
    case nil: return "SIG?"
    }
  }

  /// The frames of the thread that crashed, innermost first, as `#0 JustSayIt +123456`: binary name and offset only. MetricKit
  /// gives the call stack tree as JSON (`callStacks[].callStackRootFrames[].subFrames[]`).
  public static func frames(fromCallStackJSON data: Data, limit: Int = 24) -> [String] {
    guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let stacks = root["callStacks"] as? [[String: Any]] else { return [] }
    let stack = stacks.first { ($0["threadAttributed"] as? Bool) == true } ?? stacks.first
    guard var frame = (stack?["callStackRootFrames"] as? [[String: Any]])?.first else { return [] }
    var out: [String] = []
    while out.count < limit {
      let name = (frame["binaryName"] as? String) ?? "?"
      let offset = (frame["offsetIntoBinaryTextSegment"] as? Int) ?? Int((frame["offsetIntoBinaryTextSegment"] as? Double) ?? 0)
      out.append("#\(out.count) \(name) +\(offset)")
      guard let next = (frame["subFrames"] as? [[String: Any]])?.first else { break }
      frame = next
    }
    // MetricKit lists the outermost frame first: the crash site is the last one.
    return out.reversed().enumerated().map { i, f in "#\(i) " + f.split(separator: " ", maxSplits: 1).dropFirst().joined(separator: " ") }
  }

  /// `message` (a few lines), `code` ("EXC_BAD_ACCESS/SIGSEGV") and the signature that dedupes repeats.
  public static func summary(exceptionType: Int?, exceptionCode: Int?, signal: Int?, terminationReason: String?, appVersion: String,
                             frames: [String]) -> (message: String, code: String, signature: String) {
    let code = "\(exceptionName(exceptionType))/\(signalName(signal))"
    var lines = ["The app crashed (reported by macOS on the next launch).",
                 "Version \(appVersion), \(code)" + (exceptionCode.map { ", exception code \($0)" } ?? "")]
    if let r = terminationReason, !r.isEmpty { lines.append("Reason: " + DiagRedactor.oneLine(r, max: 200)) }
    if !frames.isEmpty { lines.append("Top frames:"); lines += frames.prefix(20).map { "  " + $0 } }
    let top = frames.first.map { String($0.split(separator: " ", maxSplits: 1).dropFirst().joined(separator: " ")) } ?? ""
    return (lines.joined(separator: "\n"), code, "app|crash|\(code)|\(top)")
  }
}
