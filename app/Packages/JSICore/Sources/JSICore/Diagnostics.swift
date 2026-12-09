import Foundation
import os

// The app's own diagnostic log, and the rules that keep it (and every error or crash report built from it) free of anything
// personal. Full description: docs/diagnostics.md.
//
// - `DiagnosticsLog` is an append-only 0600 file in the support folder, about 1 MB at most (two files of half that, the older
//   one replaced when the newer one fills). One line per event: `ISO time · level · area · message`. It is also mirrored to
//   `os.Logger` (subsystem com.kennylim.justsayit), so Console shows the same lines.
// - What goes in is an event and an error type and code, never content: no dictated text, no audio, no keys, no file paths
//   with the user's name, nothing about which app was in use. `DiagRedactor` is a second net under that rule: every line is
//   scrubbed when it is written and again when it is read back for a report.
// - `DiagnosticsLog.shared` writes nowhere until the app calls `attach(url:)` at a real launch, so previews, self-checks and
//   the unit tests can never reach the real support folder.

public enum DiagLevel: String, Sendable, CaseIterable { case info, warn, error }

/// What part of the app a line is about.
public enum DiagArea: String, Sendable, CaseIterable {
  case app, engine, cloud, update, licence, improve, hotkey, permissions
  case modelDownload = "model download"
}

/// One logged event, as handed to the report queue (error level only).
public struct DiagEvent: Sendable, Equatable {
  public var level: DiagLevel
  public var area: DiagArea
  /// The scrubbed, one-line message (what is in the log file after the area).
  public var message: String
  public var domain: String?
  public var code: String?
  /// Stable for the same kind of problem, so a repeat is not reported twice: `area|domain|code`, or `area|normalised message`.
  public var signature: String
  public var date: Date
}

// MARK: - what an error is called

/// Lets an error say its own short code without a payload (an HTTP status is fine, text from a server or a user is not).
public protocol DiagCoded { var diagCode: String { get } }

extension CloudError: DiagCoded {
  public var diagCode: String {
    switch self {
    case .http(let status, _): return "http-\(status)"
    case .noKey: return "noKey"
    case .badURL: return "badURL"
    case .noModel: return "noModel"
    case .timeout: return "timeout"
    case .network: return "network"
    case .badResponse: return "badResponse"
    case .unsafeURL: return "unsafeURL"
    }
  }
}

extension ModelError: DiagCoded {
  public var diagCode: String {
    switch self {
    case .httpStatus(let c): return "httpStatus-\(c)"
    case .manifestMissing: return "manifestMissing"
    case .invalidManifest: return "invalidManifest"
    case .notPinned: return "notPinned"
    case .insecureURL: return "insecureURL"
    case .insecureRedirect: return "insecureRedirect"
    case .sizeMismatch: return "sizeMismatch"
    case .hashMismatch: return "hashMismatch"
    case .tooLarge: return "tooLarge"
    }
  }
}

public enum DiagErrorInfo {
  /// The error's type (its domain) and a short code. Never the error's text: `localizedDescription` can carry a server's words,
  /// a file name or something the user typed, so it is not used. A Swift enum gives its case name (without what it carries),
  /// an `NSError` its domain and number.
  public static func describe(_ error: Error) -> (domain: String, code: String) {
    if error is CancellationError { return ("Swift.CancellationError", "cancelled") }
    if let coded = error as? DiagCoded { return (String(reflecting: type(of: error)), coded.diagCode) }
    let mirror = Mirror(reflecting: error)
    if mirror.displayStyle == .enum {
      let name = mirror.children.first?.label ?? String(describing: error)
      return (String(reflecting: type(of: error)), String(name.prefix(60)))
    }
    let ns = error as NSError
    return (ns.domain, String(ns.code))
  }

  /// "CloudError.http-429": for a sentence.
  public static func short(_ error: Error) -> String {
    let d = describe(error)
    return (d.domain.split(separator: ".").last.map(String.init) ?? d.domain) + "." + d.code
  }
}

// MARK: - redaction

public enum DiagRedactor {
  public static let maxLineChars = 400

  private static func rx(_ p: String, _ o: NSRegularExpression.Options = []) -> NSRegularExpression {
    // The patterns are literals in this file, so a failure here is a programming error.
    try! NSRegularExpression(pattern: p, options: o)
  }

  private static let otherHomes = rx(#"/Users/[^/\s"'<>:;,)\]]+"#)
  private static let bearer = rx(#"\bBearer\s+[A-Za-z0-9._~+/=\-]+"#, [.caseInsensitive])
  private static let assigned = rx(#"\b(api[_-]?key|apikey|key|licen[cs]e|token|secret|password|passwd|authorization)(\s*[=:]\s*)("[^"]*"|'[^']*'|[^\s&,;]+)"#, [.caseInsensitive])
  private static let knownKeys = rx(#"\b(?:sk|gsk|pk|rk|xai|ghp|gho|ghs|github_pat|glpat|xox[abprs])[-_][A-Za-z0-9_\-]{10,}|\bAIza[0-9A-Za-z_\-]{25,}|\bya29\.[0-9A-Za-z_\-]{20,}"#)
  private static let participantToken = rx(#"\bp_[A-Z2-7]{16}\.[0-9a-fA-F]{16,}"#)
  private static let participantId = rx(#"\bp_[A-Z2-7]{16}\b"#)
  private static let licence = rx(#"[A-Za-z0-9_\-]{16,}\.[A-Za-z0-9_\-]{16,}(?:\.[A-Za-z0-9_\-]{8,})?"#)
  private static let stripeIds = rx(#"\b(?:lic|cus|sub|cs|price|prod)_[A-Za-z0-9]{6,}"#)
  private static let longToken = rx(#"\b(?=[A-Za-z_\-]*\d)[A-Za-z0-9_\-]{32,}\b"#)
  private static let email = rx(#"[A-Za-z0-9._%+\-]+@[A-Za-z0-9\-]+(?:\.[A-Za-z0-9\-]+)+"#)
  private static let url = rx(#"[A-Za-z][A-Za-z0-9+.\-]*://[^\s"'<>)\]]+"#)
  private static let ipv4 = rx(#"\b\d{1,3}(?:\.\d{1,3}){3}\b"#)

  private static func replace(_ r: NSRegularExpression, in s: String, _ template: String) -> String {
    r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
  }

  /// The user's home folder in all the ways this process knows it.
  private static let homes: [String] = {
    var out: Set<String> = [NSHomeDirectory(), "/Users/\(NSUserName())"]
    #if os(macOS)
    out.insert(FileManager.default.homeDirectoryForCurrentUser.path)
    #endif
    if let pw = getpwuid(getuid()), let d = pw.pointee.pw_dir { out.insert(String(cString: d)) }
    return out.filter { $0.count > 1 && $0 != "/Users" && $0 != "/var" && $0 != "/" }.sorted { $0.count > $1.count }
  }()

  /// Home folder → `~`, keys, tokens and licences dropped by pattern. Keeps line breaks and the person's own words.
  /// `homes` is only for the checks (a made-up home folder).
  public static func scrubSecrets(_ text: String, homes override: [String]? = nil) -> String {
    var s = text
    for h in override ?? homes { s = s.replacingOccurrences(of: h, with: "~") }
    s = replace(otherHomes, in: s, "~")
    s = replace(bearer, in: s, "Bearer <redacted>")
    s = replace(assigned, in: s, "$1$2<redacted>")
    s = replace(participantToken, in: s, "<token>")
    s = replace(knownKeys, in: s, "<key>")
    s = replace(stripeIds, in: s, "<id>")
    s = replace(participantId, in: s, "p_<id>")
    s = replace(licence, in: s, "<licence>")
    s = replace(longToken, in: s, "<redacted>")
    return s
  }

  /// One log line's text: `scrubSecrets`, plus addresses (web addresses other than our own, IP addresses) and e-mail addresses
  /// dropped, on a single line without control characters, at most `maxLineChars` long.
  public static func line(_ text: String, homes override: [String]? = nil) -> String {
    var s = scrubSecrets(text, homes: override)
    s = replace(email, in: s, "<email>")
    // Web addresses: only our own server is kept (a person's own server address is theirs); the rest becomes <url>.
    let ns = s as NSString
    var out = ""
    var last = 0
    for m in url.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
      out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
      let found = ns.substring(with: m.range)
      let host = URL(string: found)?.host?.lowercased() ?? ""
      out += (host.hasSuffix("justsayit.workers.dev") || host == "justsayit.app" || host.hasSuffix(".justsayit.app")) ? found : "<url>"
      last = m.range.location + m.range.length
    }
    out += ns.substring(from: last)
    s = replace(ipv4, in: out, "<ip>")
    return oneLine(s, max: maxLineChars)
  }

  /// Control characters (and line breaks) become spaces, runs of spaces one space, then cut to `max` characters.
  public static func oneLine(_ s: String, max: Int) -> String {
    var cleaned = String.UnicodeScalarView()
    var lastSpace = false
    for u in s.unicodeScalars {
      let isSpace = u.properties.isWhitespace || u.value < 0x20 || (0x7f...0x9f).contains(u.value)
      if isSpace {
        if !lastSpace { cleaned.append(" ") }
        lastSpace = true
      } else {
        cleaned.append(u)
        lastSpace = false
      }
    }
    let t = String(cleaned).trimmingCharacters(in: .whitespaces)
    return t.count > max ? String(t.prefix(max - 1)) + "…" : t
  }

  /// Free text kept as written (line breaks too), minus control characters and anything secret, at most `max` characters.
  public static func freeText(_ text: String, max: Int, homes override: [String]? = nil) -> String {
    let s = scrubSecrets(text, homes: override)
    var kept = String.UnicodeScalarView()
    for u in s.unicodeScalars where u == "\n" || u == "\t" || (u.value >= 0x20 && !(0x7f...0x9f).contains(u.value)) { kept.append(u) }
    let t = String(kept).trimmingCharacters(in: .whitespacesAndNewlines)
    return t.count > max ? String(t.prefix(max)) : t
  }
}

// MARK: - private files

/// Small file helpers shared by the log and the report queue: never follow a symlink, always 0600 in a 0700 folder.
enum DiagFile {
  static func read(_ url: URL, maxBytes: Int) -> Data? {
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var st = stat()
    guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, Int(st.st_size) <= maxBytes else { return nil }
    return FileHandle(fileDescriptor: fd, closeOnDealloc: false).readDataToEndOfFile()
  }

  static func size(_ url: URL) -> Int {
    var st = stat()
    return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG ? Int(st.st_size) : 0
  }

  /// Appends to a 0600 file (created when missing). False when it could not (a symlink in the way, a full disk).
  @discardableResult
  static func append(_ text: String, to url: URL) -> Bool {
    do { try JSIPaths.ensurePrivateDirectory(url.deletingLastPathComponent()) } catch { return false }
    let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    _ = fchmod(fd, 0o600)
    let bytes = Array(text.utf8)
    var off = 0
    while off < bytes.count {
      let n = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!.advanced(by: off), bytes.count - off) }
      if n < 0 { if errno == EINTR { continue }; return false }
      if n == 0 { return false }
      off += n
    }
    return true
  }

  /// Hidden temporary file (0600) then rename; the folder is made 0700; excluded from backups.
  static func writeAtomic(_ data: Data, to file: URL) throws {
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

// MARK: - the log

public final class DiagnosticsLog: @unchecked Sendable {
  /// The app's log. Writes only to memory and `os.Logger` until `attach(url:)`.
  public static let shared = DiagnosticsLog(url: nil)

  /// Both files together stay under this (each holds half; when the newer one fills, it replaces the older).
  public static let maxBytes = 1 << 20
  public static let subsystem = "com.kennylim.justsayit"
  /// The most lines kept in memory while no file is attached.
  static let ringLines = 400

  public static var defaultURL: URL { JSIPaths.supportDirectory.appendingPathComponent("diagnostics.log") }

  private let queue = DispatchQueue(label: "JustSayIt.diagnostics", qos: .utility)
  private let lock = NSLock()
  private var url: URL?
  private let maxBytes: Int
  private let mirror: Bool
  private let now: @Sendable () -> Date
  private var ring: [String] = []
  private var lastKey = ""
  private var lastAt = Date.distantPast
  private var handler: (@Sendable (DiagEvent, () -> [String]) -> Void)?
  private let stamp: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f
  }()

  public init(url: URL?, maxBytes: Int = DiagnosticsLog.maxBytes, mirrorToOSLog: Bool = true, now: @escaping @Sendable () -> Date = { Date() }) {
    self.url = url
    self.maxBytes = maxBytes
    self.mirror = mirrorToOSLog
    self.now = now
  }

  /// Starts writing to `url` (the app does this once, at a real launch); lines kept in memory so far go in first.
  public func attach(url: URL) {
    queue.sync {
      guard self.url == nil else { return }
      self.url = url
      if !ring.isEmpty { appendToFile(ring.joined(separator: "\n") + "\n") }
      ring = []
    }
  }

  public var fileURL: URL? { queue.sync { url } }

  /// Error-level lines go to `handler` (the report queue) after they are written; its second argument reads the last lines
  /// of the log on demand (so the queue only pays for it when it really makes a report).
  public func setErrorHandler(_ handler: (@Sendable (DiagEvent, () -> [String]) -> Void)?) {
    lock.lock(); self.handler = handler; lock.unlock()
  }

  // MARK: writing

  /// `error`: its type and code are added to the line (never its text). `code`: a short stable word for problems that are not an `Error`.
  public func log(_ level: DiagLevel, _ area: DiagArea, _ message: String, error: Error? = nil, code: String? = nil) {
    var domain: String?
    var errCode: String? = code
    var text = DiagRedactor.line(message)
    if let error {
      let d = DiagErrorInfo.describe(error)
      domain = d.domain
      errCode = d.code
      text += " [\(DiagErrorInfo.short(error))]"
    }
    let signature: String
    if let domain, let errCode { signature = "\(area.rawValue)|\(domain)|\(errCode)" }
    else if let errCode { signature = "\(area.rawValue)|\(errCode)" }
    else { signature = "\(area.rawValue)|" + Self.normalise(text) }
    let date = now()
    let event = DiagEvent(level: level, area: area, message: text, domain: domain, code: errCode, signature: signature, date: date)
    queue.async { [self] in write(event) }
  }

  public func info(_ area: DiagArea, _ message: String, error: Error? = nil) { log(.info, area, message, error: error) }
  public func warn(_ area: DiagArea, _ message: String, error: Error? = nil) { log(.warn, area, message, error: error) }
  public func error(_ area: DiagArea, _ message: String, error: Error? = nil, code: String? = nil) { log(.error, area, message, error: error, code: code) }

  /// A cloud failure: being offline or timing out is only noted (the person's network is not our bug); anything else is an error.
  public func cloudFailure(_ message: String, _ error: Error) {
    switch error {
    case CloudError.timeout, CloudError.network, CloudError.noKey, CloudError.noModel, CloudError.badURL, CloudError.unsafeURL: log(.warn, .cloud, message, error: error)
    case is CancellationError: break
    default: log(.error, .cloud, message, error: error)
    }
  }

  private static func normalise(_ s: String) -> String {
    String(s.lowercased().map { $0.isNumber ? "#" : $0 }.prefix(60))
  }

  private func write(_ e: DiagEvent) {
    let key = "\(e.level.rawValue)|\(e.area.rawValue)|\(e.message)"
    if key == lastKey, e.date.timeIntervalSince(lastAt) < 10 { return }   // the same line again within 10 s: skipped
    lastKey = key
    lastAt = e.date
    let line = "\(stamp.string(from: e.date)) · \(e.level.rawValue) · \(e.area.rawValue) · \(e.message)"
    if url != nil {
      appendToFile(line + "\n")
    } else {
      ring.append(line)
      if ring.count > Self.ringLines { ring.removeFirst(ring.count - Self.ringLines) }
    }
    if mirror {
      let logger = Logger(subsystem: Self.subsystem, category: e.area.rawValue)
      switch e.level {
      case .info: logger.info("\(e.message, privacy: .public)")
      case .warn: logger.warning("\(e.message, privacy: .public)")
      case .error: logger.error("\(e.message, privacy: .public)")
      }
    }
    if e.level == .error {
      lock.lock(); let h = handler; lock.unlock()
      h?(e) { [self] in tailOnQueue(200) }
    }
  }

  private var rotatedURL: URL? { url.map { $0.deletingLastPathComponent().appendingPathComponent($0.lastPathComponent + ".1") } }

  private func appendToFile(_ text: String) {
    guard let url else { return }
    if DiagFile.size(url) + text.utf8.count > maxBytes / 2, let old = rotatedURL {
      rename(url.path, old.path)   // replaces the older half; the new line starts a fresh file
    }
    DiagFile.append(text, to: url)
  }

  // MARK: reading

  /// The last `count` lines, oldest first, each scrubbed again on the way out.
  public func tail(_ count: Int = 200) -> [String] { queue.sync { tailOnQueue(count) } }

  private func tailOnQueue(_ count: Int) -> [String] {
    var lines: [String] = []
    if let url {
      for file in [rotatedURL, url].compactMap({ $0 }) {
        guard let data = DiagFile.read(file, maxBytes: maxBytes), let text = String(data: data, encoding: .utf8) else { continue }
        lines += text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
      }
    } else {
      lines = ring
    }
    return lines.suffix(count).map { DiagRedactor.line($0) }
  }

  /// Waits until everything logged so far is written (the checks and a quit).
  public func flush() { queue.sync {} }
}
