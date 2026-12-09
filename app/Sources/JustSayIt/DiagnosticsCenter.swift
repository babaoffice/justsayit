import AppKit
import Combine
import JSICore
import MetricKit

// Crash and error reports, the app's side (the logic is JSICore `Diagnostics.swift` and `DiagReports.swift`; docs/diagnostics.md).
//
// - The log is always written (a private file on this Mac). Nothing leaves this Mac unless automatic reports are on, or the
//   person presses "Report a problem…" and sends what the sheet showed.
// - Automatic reports: off for everyone, on by default for Improvement Program members, and the person's own choice wins.
//   While it is not yet known whether this Mac is in the program (the Keychain is read in the background), events are held in
//   memory, then queued or dropped once it is known.
// - Crashes come two ways: MetricKit (macOS delivers a crash report on the next launch) and a small "did the last run end with a
//   normal quit" file, for the cases MetricKit does not deliver.
// - Never during a dictation, and never any UI for a failure to send.

/// One thing that may become a report, before the setting decides.
struct DiagPending: Sendable {
  var kind: DiagKind
  var signature: String
  var message: String
  var area: String?
  var domain: String?
  var code: String?
  var appVersion: String?
  var at: Date
  var tail: [String]
}

/// What the background threads may read: is membership known, is it on, and the events held until it is known.
final class DiagGate: @unchecked Sendable {
  private let lock = NSLock()
  private var known = false
  private var member = false
  private var enabled = false
  private var held: [DiagPending] = []

  var state: (known: Bool, member: Bool, enabled: Bool) { lock.lock(); defer { lock.unlock() }; return (known, member, enabled) }
  var isEnabled: Bool { lock.lock(); defer { lock.unlock() }; return enabled }
  var isMember: Bool { lock.lock(); defer { lock.unlock() }; return member }

  func set(known: Bool, member: Bool, enabled: Bool) {
    lock.lock(); self.known = known; self.member = member; self.enabled = enabled; lock.unlock()
  }

  /// Keeps `make()`'s result when membership is not known yet. False when it is known (the caller decides).
  func holdIfUnknown(_ make: () -> DiagPending) -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard !known else { return false }
    if held.count < 20 { held.append(make()) }
    return true
  }

  func takeHeld() -> [DiagPending] { lock.lock(); defer { lock.unlock() }; let h = held; held = []; return h }
}

/// Whether a dictation is going on, read by the sender (it waits then).
final class DiagBusy: @unchecked Sendable {
  @MainActor var provider: () -> Bool = { false }
}

enum DiagSendResult: Equatable {
  case sent
  case failed(String)
}

@MainActor
final class DiagnosticsCenter: ObservableObject {
  /// The real one: the app's log file, `UserDefaults.standard`, the Keychain sign-in, the real server. Only the app uses it.
  static let shared = DiagnosticsCenter.live()

  /// The setting as it works now (the person's choice, or the member default).
  @Published private(set) var autoEnabled = false
  @Published private(set) var isMember = false
  /// The person has chosen; false = it follows membership.
  @Published private(set) var hasChoice = false
  /// Set to open the "Report a problem" sheet (the card's button, the menu).
  @Published var reportOpen = false

  let log: DiagnosticsLog
  let live: Bool
  let busy = DiagBusy()
  private let prefs: DiagPrefs
  private let gate = DiagGate()
  private let reporter: DiagReporter?
  private let client: DiagClient
  private let credentials: ImproveCredentialStore
  private let environment: @Sendable () -> DiagEnvironment
  private let exitMarker: ExitMarker
  private var known = false
  private var cancellables = Set<AnyCancellable>()
  private var sendTask: Task<Void, Never>?
  private var receiver: MetricKitReceiver?
  private var started = false

  /// `membership`: (is it known, is this Mac in the Improvement Program). `reporter` nil = nothing is ever sent automatically
  /// (the preview). `live` false: "Report a problem" does not touch the network either.
  init(log: DiagnosticsLog, prefs: DiagPrefs, reporter: DiagReporter?, client: DiagClient, credentials: ImproveCredentialStore,
       environment: @escaping @Sendable () -> DiagEnvironment, exitMarker: ExitMarker, live: Bool,
       membership: AnyPublisher<(known: Bool, joined: Bool), Never>) {
    self.log = log
    self.prefs = prefs
    self.reporter = reporter
    self.client = client
    self.credentials = credentials
    self.environment = environment
    self.exitMarker = exitMarker
    self.live = live
    hasChoice = prefs.explicit != nil
    membership.receive(on: DispatchQueue.main).sink { [weak self] m in
      MainActor.assumeIsolated { self?.membershipChanged(known: m.known, joined: m.joined) }
    }.store(in: &cancellables)
  }

  /// The wiring the app uses: the real log file, queue, defaults and Improvement Program.
  private static func live() -> DiagnosticsCenter {
    let improve = ImprovementProgram.shared
    return make(log: .shared, prefs: DiagPrefs(defaults: .standard), store: DiagQueueStore(url: DiagQueueStore.defaultURL), client: DiagClient(),
                credentials: KeychainImproveCredentials(), exitMarker: ExitMarker(url: ExitMarker.defaultURL), live: true,
                membership: improve.$loaded.combineLatest(improve.$joined).map { (known: $0, joined: $1) }.eraseToAnyPublisher())
  }

  /// Builds a center and its reporter, tied together through the gate (what the sender may read from other threads). `store` nil =
  /// no automatic sending at all. The self-checks use this with temporary files and a mocked session.
  static func make(log: DiagnosticsLog, prefs: DiagPrefs, store: DiagQueueStore?, client: DiagClient, credentials: ImproveCredentialStore,
                   environment: (@Sendable () -> DiagEnvironment)? = nil, exitMarker: ExitMarker, live: Bool,
                   membership: AnyPublisher<(known: Bool, joined: Bool), Never>) -> DiagnosticsCenter {
    let gateRef = GateRef()
    let holder = DiagBusyHolder()
    let env: @Sendable () -> DiagEnvironment = environment ?? { DiagEnvironment.current(appVersion: DiagnosticsCenter.appVersion, plan: DiagnosticsCenter.planName()) }
    let reporter = store.map { store in
      DiagReporter(store: store, client: client, enabled: { gateRef.gate?.isEnabled ?? false },
                   busy: { await MainActor.run { holder.center?.busy.provider() ?? false } },
                   token: { (gateRef.gate?.isMember ?? false) ? credentials.load()?.token : nil }, environment: env)
    }
    let center = DiagnosticsCenter(log: log, prefs: prefs, reporter: reporter, client: client, credentials: credentials, environment: env,
                                   exitMarker: exitMarker, live: live, membership: membership)
    gateRef.gate = center.gate
    holder.center = center
    return center
  }

  nonisolated static let appVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.3.0"

  /// free, byok or cloud: the plan in use, as the report names it.
  nonisolated static func planName() -> String {
    switch ModelConfig.shared.effectivePlan {
    case .byok: return "byok"
    case .managed: return "cloud"
    default: return "free"
    }
  }

  // MARK: start (the real app, once)

  func start() {
    guard live, !started else { return }
    started = true
    log.attach(url: DiagnosticsLog.defaultURL)
    log.info(.app, "launch, version \(Self.appVersion)")
    log.setErrorHandler { [weak self, gate, reporter] event, tail in
      let make = {
        DiagPending(kind: .error, signature: event.signature, message: event.message, area: event.area.rawValue, domain: event.domain,
                    code: event.code, appVersion: nil, at: event.date, tail: tail())
      }
      if gate.holdIfUnknown(make) { return }
      guard gate.isEnabled, let reporter else { return }
      let queued = reporter.submit(kind: .error, signature: event.signature, message: event.message, area: event.area.rawValue,
                                   domain: event.domain, code: event.code, at: event.date, logTail: tail)
      if queued { Task { @MainActor in self?.kick(after: 5) } }
    }
    // The last run: did it end with a normal quit?
    if let previous = exitMarker.begin(version: Self.appVersion), !previous.cleanExit {
      log.error(.app, "the previous run (version \(previous.version)) did not end with a normal quit: a crash, a force quit or a power cut", code: "unclean-exit")
    }
    let r = MetricKitReceiver { [weak self] pending in Task { @MainActor in self?.accept(pending) } }
    receiver = r
    MXMetricManager.shared.add(r)
  }

  /// Called at a normal quit, before the process leaves.
  func markCleanExit() {
    log.info(.app, "quit")
    log.flush()
    exitMarker.markClean()
  }

  // MARK: the setting

  func setAuto(_ on: Bool) {
    prefs.set(on)
    hasChoice = true
    recompute()
    if !on { kick(after: 0) }   // the sender drops what was queued
  }

  private func membershipChanged(known: Bool, joined: Bool) {
    self.known = known
    isMember = joined
    recompute()
  }

  private func recompute() {
    let on = prefs.effective(isMember: isMember)
    if autoEnabled != on { autoEnabled = on }
    gate.set(known: known, member: isMember, enabled: on)
    guard known else { return }
    for p in gate.takeHeld() { submit(p) }
  }

  // MARK: queueing and sending

  /// Something that may be reported (a crash from MetricKit); waits until membership is known.
  func accept(_ p: DiagPending) {
    if gate.holdIfUnknown({ p }) { return }
    submit(p)
  }

  private func submit(_ p: DiagPending) {
    guard gate.isEnabled, let reporter else { return }
    let queued = reporter.submit(kind: p.kind, signature: p.signature, message: p.message, area: p.area, domain: p.domain, code: p.code,
                                 appVersion: p.appVersion, at: p.at, logTail: { p.tail })
    if queued { kick(after: 5) }
  }

  /// Wakes the sender (it sends in the background and waits while a dictation is going on).
  private func kick(after seconds: TimeInterval) {
    guard live, let reporter, sendTask == nil else { return }
    sendTask = Task { [weak self] in
      try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
      let outcome = await reporter.runDue()
      self?.sendTask = nil
      if case .waiting(let until) = outcome { self?.kick(after: min(3600, max(5, until.timeIntervalSinceNow))) }
    }
  }

  // MARK: "Report a problem…"

  /// The log tail is read once when the sheet opens, so the preview does not change under the person's hands.
  func logTail() -> [String] { log.tail(DiagBuild.maxLogLines) }

  func makeUserReport(text: String, email: String, log lines: [String]) -> DiagReport {
    DiagBuild.report(kind: .user, message: text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(no description)" : text,
                     area: "user", at: Date(), email: email, log: lines, env: environment())
  }

  /// The Improvement Program id that goes with a report from a member (the server reads it from the token): shown in the sheet.
  func participantId() async -> String? {
    guard isMember else { return nil }
    let creds = credentials
    return await Task.detached(priority: .userInitiated) { creds.load()?.participant }.value
  }

  func send(_ report: DiagReport) async -> DiagSendResult {
    guard live else {   // the preview: nothing leaves
      try? await Task.sleep(nanoseconds: 600_000_000)
      return .sent
    }
    let creds = credentials
    let member = isMember
    let token = member ? await Task.detached(priority: .userInitiated) { creds.load()?.token }.value : nil
    switch await client.send(report, token: token) {
    case .ok:
      log.info(.app, "problem report sent")
      return .sent
    case .rateLimited: return .failed("Too many reports from this network today. Please try again tomorrow.")
    case .network: return .failed("Couldn't reach the server. Check your connection and try again.")
    case .rejected, .tooLarge, .badCode: return .failed("The server didn't accept the report. Check the email address and try again.")
    case .insecure: return .failed("Couldn't send: the connection isn't secure.")
    case .unauthorized, .gone: return .failed("Couldn't send the report. Please try again.")
    case .server: return .failed("The server had a problem. Please try again in a few minutes.")
    }
  }

  /// Opens the sheet (from the menu: the window comes up on Settings first).
  func openReport() { reportOpen = true }

  // MARK: previews

  /// `--preview-diag=member|nonmember|choseoff` for the Settings card; the log is made-up lines in memory, no network, no file.
  static func preview() -> DiagnosticsCenter {
    let state = CommandLine.arguments.first { $0.hasPrefix("--preview-diag=") }.map { String($0.dropFirst("--preview-diag=".count)) } ?? "nonmember"
    let suiteName = "com.kennylim.justsayit.preview.diag.\(getpid())"
    let suite = UserDefaults(suiteName: suiteName)!
    suite.removePersistentDomain(forName: suiteName)
    let prefs = DiagPrefs(defaults: suite)
    if state == "choseoff" { prefs.set(false) }
    if state == "choseon" { prefs.set(true) }
    let log = DiagnosticsLog(url: nil, mirrorToOSLog: false)
    let t0 = Date()
    for (i, l) in [
      (DiagLevel.info, DiagArea.app, "launch, version 0.5.7"),
      (.info, .permissions, "microphone authorized, accessibility trusted, input monitoring granted"),
      (.info, .modelDownload, "models ready"),
      (.info, .engine, "speech engine ready"),
      (.warn, .cloud, "cloud speech failed, used this Mac [CloudError.timeout]"),
      (.error, .update, "update check failed [NSURLErrorDomain.-1009]"),
      (.info, .hotkey, "dictation key set to Right Option"),
    ].enumerated() {
      log.log(l.0, l.1, l.2)
      _ = (i, t0)
    }
    log.flush()
    let member = state == "member" || state == "choseoff"
    let creds = PreviewImproveCredentials(member ? ImproveCredentials(participant: "p_K7QMZ4XB2NFYJ3WD", token: "preview") : nil)
    let subject = CurrentValueSubject<(known: Bool, joined: Bool), Never>((known: true, joined: member))
    return DiagnosticsCenter(
      log: log, prefs: prefs, reporter: nil, client: DiagClient(baseURL: "https://diag.invalid"), credentials: creds,
      environment: { DiagEnvironment(appVersion: "0.5.7", os: "macOS 26.1", model: "Mac14,5", plan: member ? "cloud" : "free") },
      exitMarker: ExitMarker(url: nil), live: false, membership: subject.eraseToAnyPublisher())
  }
}

/// Lets `live()` build the reporter's closures before the center (and so its gate) exists.
private final class GateRef: @unchecked Sendable { var gate: DiagGate? }
final class DiagBusyHolder: @unchecked Sendable {
  @MainActor weak var center: DiagnosticsCenter?
}

// MARK: - MetricKit

/// macOS hands over a crash report (MXCrashDiagnostic) on the next launch. Only crashes are read; nothing else MetricKit offers.
final class MetricKitReceiver: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
  private let onCrash: @Sendable (DiagPending) -> Void
  init(onCrash: @escaping @Sendable (DiagPending) -> Void) { self.onCrash = onCrash }

  func didReceive(_ payloads: [MXDiagnosticPayload]) {
    for payload in payloads {
      for crash in payload.crashDiagnostics ?? [] {
        let frames = DiagCrash.frames(fromCallStackJSON: crash.callStackTree.jsonRepresentation())
        let s = DiagCrash.summary(exceptionType: crash.exceptionType?.intValue, exceptionCode: crash.exceptionCode?.intValue,
                                  signal: crash.signal?.intValue, terminationReason: crash.terminationReason,
                                  appVersion: crash.applicationVersion, frames: frames)
        DiagnosticsLog.shared.warn(.app, "crash report from macOS: \(s.code), version \(crash.applicationVersion)")
        onCrash(DiagPending(kind: .crash, signature: s.signature, message: s.message, area: "app", domain: "MetricKit.crash", code: s.code,
                            appVersion: crash.applicationVersion, at: payload.timeStampEnd, tail: DiagnosticsLog.shared.tail(200)))
      }
    }
  }
}
