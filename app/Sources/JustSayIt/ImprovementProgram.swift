import Foundation
import JSICore
import SwiftUI

// The Improvement Program, Mac side (the logic is JSICore `Improve.swift`; this is the app's wrapper).
//
// - Default OFF. A person joins with an invite code and has agreed to send their recordings and text to the JustSayIt team.
// - Only dictations made after joining, and not while paused, are ever queued. The queue is a 0600 file in the support folder.
// - Sending happens in the background with retry and back-off. Nothing here can slow or interrupt a dictation, and nothing
//   shows an error during one.
// - The participant id and the token live in the Keychain (own service, no dialog on read, read off the main thread).
// - Leaving asks the server to delete everything first; only when the server says so are the local state and the Keychain
//   cleared. Offline, the person stays joined and sees why.

/// Keychain storage for the participant id and the token: this app's own service, this device only, never a dialog on read.
struct KeychainImproveCredentials: ImproveCredentialStore {
  static let service = "com.kennylim.justsayit.improve"
  static let participantAccount = "participant"
  static let tokenAccount = "token"

  func load() -> ImproveCredentials? {
    guard let p = APIKeyStore.cachedRead(service: Self.service, account: Self.participantAccount),
          let t = APIKeyStore.cachedRead(service: Self.service, account: Self.tokenAccount) else { return nil }
    return ImproveCredentials(participant: p, token: t)
  }

  func save(_ c: ImproveCredentials) -> Bool {
    guard APIKeyStore.write(c.token, service: Self.service, account: Self.tokenAccount) == errSecSuccess else { return false }
    guard APIKeyStore.write(c.participant, service: Self.service, account: Self.participantAccount) == errSecSuccess else {
      _ = APIKeyStore.delete(service: Self.service, account: Self.tokenAccount)
      return false
    }
    return true
  }

  func clear() -> Bool {
    let a = APIKeyStore.delete(service: Self.service, account: Self.tokenAccount)
    let b = APIKeyStore.delete(service: Self.service, account: Self.participantAccount)
    return a == errSecSuccess && b == errSecSuccess
  }
}

/// What the engine said about one dictation that History does not keep.
struct ImproveCapture {
  /// The text before tidy-up.
  var raw: String
  /// A cloud step (speech or tidy-up) really ran for this dictation.
  var usedCloud: Bool

  /// local when this Mac did everything (also when a cloud step failed and this Mac took over); otherwise the plan in use.
  func engine(plan: Plan) -> ImproveEngine {
    guard usedCloud else { return .local }
    return plan == .managed ? .cloud : .byok
  }
}

/// Thread-safe yes / no, read by the sender off the main thread.
final class ImproveGate: @unchecked Sendable {
  private let lock = NSLock()
  private var joined = false
  private var uploading = false
  var isJoined: Bool { lock.lock(); defer { lock.unlock() }; return joined }
  var isUploading: Bool { lock.lock(); defer { lock.unlock() }; return uploading }
  func set(joined: Bool, uploading: Bool) { lock.lock(); self.joined = joined; self.uploading = uploading; lock.unlock() }
}

struct ImproveJoinRequest: Identifiable, Equatable {
  let id = UUID()
  var code: String
}

@MainActor
final class ImprovementProgram: ObservableObject {
  static let pausedKey = "improvePaused"

  /// The real one: Keychain, the support folder, the real server, `UserDefaults.standard`. Only the app uses it.
  static let shared = ImprovementProgram(
    credentials: KeychainImproveCredentials(), store: ImproveStateStore(url: ImproveStateStore.defaultURL),
    client: ImproveClient(), defaults: .standard, history: { HistoryStore.shared }, appVersion: AppBridge.version, live: true)

  // What the screens read.
  @Published private(set) var loaded = false
  @Published private(set) var joined = false
  @Published private(set) var paused = false
  /// The ids (lower-case UUIDs) already on the server: the "Shared" mark.
  @Published private(set) var sentIds: Set<String> = []
  @Published private(set) var sentCount = 0
  @Published private(set) var pendingCount = 0
  /// Joining or leaving is in progress.
  @Published private(set) var busy = false
  /// A line under the card: the result of the last join / leave.
  @Published var message: String?
  @Published var messageIsError = false
  /// The server does not know this sign-in (401): sending has stopped until the person leaves and joins again.
  @Published private(set) var authProblem = false
  /// Set to open the join sheet (the card, or a `justsayit://improve?code=…` link).
  @Published var joinRequest: ImproveJoinRequest?
  /// Bumped when something asks Settings to scroll to the card (the sidebar line).
  @Published private(set) var focusTick = 0
  private(set) var wantsFocus = false

  private let credentials: ImproveCredentialStore
  private let store: ImproveStateStore
  private let client: ImproveClient
  private let defaults: UserDefaults?
  private let historyProvider: () -> HistoryStore?
  private let appVersion: String
  private let live: Bool
  private let now: @Sendable () -> Date
  private let gate = ImproveGate()
  private var leaving = false
  private var started = false
  private var runner: ImproveRunner?
  private let signals: AsyncStream<Void>
  private let signal: AsyncStream<Void>.Continuation
  private var worker: Task<Void, Never>?
  private var timer: Task<Void, Never>?
  private var lastStatusCheck: Date?

  /// How long a new dictation waits before it is sent: time for its recording to land on disk and for a note to be added.
  static let sendDelay: TimeInterval = 5

  /// `defaults` nil = the paused switch is kept in memory only. `live` false (previews, checks): nothing starts by itself.
  init(credentials: ImproveCredentialStore, store: ImproveStateStore, client: ImproveClient, defaults: UserDefaults?,
       history: @escaping () -> HistoryStore?, appVersion: String, live: Bool, now: @escaping @Sendable () -> Date = { Date() }) {
    self.credentials = credentials
    self.store = store
    self.client = client
    self.defaults = defaults
    self.historyProvider = history
    self.appVersion = appVersion
    self.live = live
    self.now = now
    (signals, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    paused = defaults?.bool(forKey: Self.pausedKey) ?? false
    runner = ImproveRunner(
      client: client, store: store, credentials: credentials,
      isJoined: { [gate] in gate.isJoined }, isUploading: { [gate] in gate.isUploading },
      load: { [weak self] entry in
        guard let self else { return .skip }
        return await self.loadJob(entry)
      }, now: now)
  }

  deinit { worker?.cancel(); timer?.cancel(); signal.finish() }

  // MARK: start

  /// Reads the sign-in from the Keychain (off the main thread), starts the sender and listens for deleted History rows.
  func start() {
    guard !started else { return }
    started = true
    historyProvider()?.onUserDelete = { [weak self] ids in self?.historyRowsDeleted(ids) }
    historyProvider()?.onAnnotate = { [weak self] id in self?.noteEdited(id: id) }
    worker = Task { [weak self, signals] in
      for await _ in signals {
        guard let self else { return }
        await self.work()
      }
    }
    let creds = credentials
    Task { [weak self] in
      let c = await Task.detached(priority: .utility) { creds.load() }.value
      self?.applyLoaded(c)
    }
  }

  private func applyLoaded(_ c: ImproveCredentials?) {
    loaded = true
    if c != nil {
      setJoined(true)
      refreshCounts()
      kick()
      refreshStatus(force: true)
    } else {
      setJoined(false)
      store.reset()   // nothing to send without a sign-in
      refreshCounts()
    }
  }

  private func setJoined(_ on: Bool) {
    joined = on
    updateGate()
  }

  private func updateGate() {
    gate.set(joined: joined && !leaving, uploading: joined && !paused && !leaving && !authProblem && uploadsAllowed)
  }

  /// Only https is ever used.
  private var uploadsAllowed: Bool { ImproveWire.url(base: client.baseURL, path: "/improve/upload") != nil }

  // MARK: what the dictation path calls

  /// A dictation was added to History (and its recording attached). Queues it when the person is in the program and not
  /// paused. Cheap: no network, no disk wait.
  func noteDictation(id: UUID, text: String, capture: ImproveCapture?, plan: Plan) {
    guard joined, !paused, !leaving, !authProblem, uploadsAllowed else { return }
    let final = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !final.isEmpty else { return }
    let raw = capture?.raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let key = id.uuidString.lowercased()
    let t = now()
    store.mutate { s in
      guard !s.pending.contains(where: { $0.id == key }), !s.sent.contains(key) else { return }
      s.pending.append(ImproveEntry(id: key, raw: (raw?.isEmpty == false && raw != final) ? raw : nil,
                                    engine: (capture?.engine(plan: plan) ?? .local).rawValue,
                                    enqueued: t, notBefore: t.addingTimeInterval(Self.sendDelay)))
    }
    refreshCounts()
    kick(after: Self.sendDelay + 0.2)
  }

  /// The person added, changed or cleared the note on a History row. A row already on the server is queued again under the
  /// same id (the server updates it): text only when its recording went already, with the recording when it did not. A row
  /// still waiting reads the note when it is sent, so it only needs to know that the note changed. Nothing is queued when
  /// the person is not joined, or paused.
  func noteEdited(id: UUID) {
    guard joined, !paused, !leaving, !authProblem, uploadsAllowed else { return }
    let key = id.uuidString.lowercased()
    let t = now()
    store.mutate { s in
      if let i = s.pending.firstIndex(where: { $0.id == key }) {
        s.pending[i].revision += 1   // waiting or being sent right now: it carries the latest note, or goes again after this send
        return
      }
      guard s.sent.contains(key) else { return }
      s.pending.append(ImproveEntry(id: key, engine: "local", enqueued: t, notBefore: t.addingTimeInterval(Self.sendDelay),
                                    textOnly: s.audioSent.contains(key), isUpdate: true))
    }
    refreshCounts()
    kick(after: Self.sendDelay + 0.2)
  }

  /// True when this row is on the server.
  func isShared(_ id: UUID) -> Bool { sentIds.contains(id.uuidString.lowercased()) }
  /// True when this row is queued (not sent yet).
  func isPending(_ id: UUID) -> Bool { joined && store.snapshot.pending.contains { $0.id == id.uuidString.lowercased() } }

  // MARK: pause, remove one, leave

  func setPaused(_ on: Bool) {
    guard on != paused else { return }
    paused = on
    defaults?.set(on, forKey: Self.pausedKey)
    updateGate()
    if !on { kick() }
  }

  /// "Remove from Improvement Program": a row still waiting is just taken off the queue; a row on the server is deleted there
  /// (retried until the server confirms).
  func removeFromProgram(_ id: UUID) {
    guard joined else { return }
    let key = id.uuidString.lowercased()
    let t = now()
    store.mutate { s in
      s.pending.removeAll { $0.id == key }
      s.audioSent.removeAll { $0 == key }
      if s.sent.contains(key) {
        s.sent.removeAll { $0 == key }
        s.sentCount = max(0, s.sentCount - 1)
        if !s.deletes.contains(where: { $0.id == key }) { s.deletes.append(ImproveDelete(id: key, notBefore: t)) }
      }
    }
    refreshCounts()
    kick()
  }

  private func historyRowsDeleted(_ ids: [UUID]) {
    guard joined else { return }
    for id in ids { removeFromProgram(id) }   // best effort: failures are retried in the background
  }

  /// Leaves the program and asks the server to delete everything. Returns true when it did. When it could not (offline, an
  /// error) nothing is cleared: the person stays joined and `message` says why.
  @discardableResult
  func leave() async -> Bool {
    guard joined, !busy else { return false }
    busy = true
    leaving = true
    message = nil
    updateGate()
    defer { busy = false; leaving = false; updateGate() }
    let creds = credentials
    guard let c = await Task.detached(priority: .userInitiated, operation: { creds.load() }).value else {
      await clearEverything(message: "Left. Your data was deleted.", isError: false)   // nothing signed in on this Mac
      return true
    }
    switch await client.leave(token: c.token) {
    case .ok(let data):
      guard ImproveWire.leaveConfirmed(data) else { return fail("The server didn't confirm, so nothing was deleted. Try again later.") }
      await clearEverything(message: "Left. Your data was deleted.", isError: false)
      return true
    case .gone:
      await clearEverything(message: "Left. Your data was deleted.", isError: false)   // already left or removed: nothing of ours remains
      return true
    case .unauthorized:
      await clearEverything(message: "Left. The server no longer knew this Mac.", isError: false)
      return true
    case .rateLimited: return fail("Too many tries. Nothing was deleted. Try again in a minute.")
    case .network: return fail("Couldn't reach the server, so nothing was deleted. You're still in. Try again when you're online.")
    default: return fail("Something went wrong, so nothing was deleted. Try again later.")
    }
  }

  private func fail(_ text: String) -> Bool {
    message = text
    messageIsError = true
    return false
  }

  /// The server ended this participant (410): the local side follows.
  private func remoteLeft() {
    Task { await clearEverything(message: "You're no longer in the Improvement Program.", isError: false) }
  }

  private func clearEverything(message text: String, isError: Bool) async {
    let creds = credentials
    _ = await Task.detached(priority: .userInitiated) { creds.clear() }.value
    store.reset()
    defaults?.set(false, forKey: Self.pausedKey)
    paused = false
    authProblem = false
    joined = false
    refreshCounts()
    updateGate()
    message = text
    messageIsError = isError
  }

  // MARK: join

  func openJoin(code: String?) {
    message = nil
    if joined { focusCard(); return }
    joinRequest = ImproveJoinRequest(code: code ?? "")
    focusCard()
  }

  /// Asks Settings to scroll to the card.
  func focusCard() {
    wantsFocus = true
    focusTick += 1
  }

  func focusHandled() { wantsFocus = false }

  /// Joins with an invite code. Returns nil on success, or the sentence to show.
  func join(code raw: String) async -> String? {
    guard !busy else { return nil }
    guard let code = ImproveLink.normalise(raw) else { return "Enter your invite code." }
    guard uploadsAllowed else { return "Couldn't join: the connection isn't secure." }
    busy = true
    defer { busy = false }
    switch await client.join(code: code, device: Self.deviceModel(), appVersion: appVersion) {
    case .ok(let data):
      guard let reply = ImproveWire.parseJoin(data) else { return "Unexpected answer from the server. Try again later." }
      let creds = credentials
      let saved = await Task.detached(priority: .userInitiated) { creds.save(ImproveCredentials(participant: reply.participant, token: reply.token)) }.value
      guard saved else {
        _ = await client.leave(token: reply.token)   // do not leave a participant on the server that this Mac can't use
        return "Couldn't save your sign-in in the Keychain. Nothing was shared."
      }
      store.reset()   // a fresh start: nothing from before joining is ever queued
      defaults?.set(false, forKey: Self.pausedKey)
      paused = false
      authProblem = false
      message = nil
      setJoined(true)
      refreshCounts()
      refreshStatus(force: true)
      return nil
    case .badCode: return "That invite code isn't valid."
    case .rateLimited: return "Too many tries. Try again in a few minutes."
    case .network: return "Couldn't reach the server. Check your connection."
    case .insecure: return "Couldn't join: the connection isn't secure."
    default: return "Something went wrong. Try again later."
    }
  }

  /// A short, not personal name of this Mac's model ("Mac14,5"); never the computer's own name.
  nonisolated static func deviceModel() -> String {
    var size = 0
    sysctlbyname("hw.model", nil, &size, nil, 0)
    guard size > 1 else { return "Mac" }
    var buf = [CChar](repeating: 0, count: size)
    sysctlbyname("hw.model", &buf, &size, nil, 0)
    return String(cString: buf)
  }

  // MARK: status

  /// Asks the server how many items it holds (once a minute at most) and follows its answer.
  func refreshStatus(force: Bool = false) {
    guard live, joined, !leaving else { return }
    if !force, let last = lastStatusCheck, now().timeIntervalSince(last) < 60 { return }
    lastStatusCheck = now()
    let creds = credentials
    Task { [weak self] in
      guard let c = await Task.detached(priority: .utility, operation: { creds.load() }).value, let self else { return }
      switch await self.client.status(token: c.token) {
      case .ok(let data):
        guard let st = ImproveWire.parseStatus(data) else { return }
        if st.joined {
          self.store.mutate { $0.sentCount = st.items }
          self.refreshCounts()
        } else {
          self.remoteLeft()
        }
      case .gone: self.remoteLeft()
      case .unauthorized: self.markAuthProblem()
      default: break
      }
    }
  }

  private func markAuthProblem() {
    authProblem = true
    updateGate()
  }

  // MARK: the sender

  /// Wakes the sender (now, or after a delay).
  private func kick(after seconds: TimeInterval = 0) {
    guard started, live else { return }
    if seconds <= 0 { signal.yield(); return }
    Task { [weak self] in
      try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
      self?.signal.yield()
    }
  }

  private func work() async {
    guard let runner else { return }
    let outcome = await runner.runDue()
    refreshCounts()
    switch outcome {
    case .idle: break
    case .waiting(let until): schedule(until)
    case .left: remoteLeft()
    case .authProblem: markAuthProblem()
    }
  }

  private func schedule(_ until: Date) {
    timer?.cancel()
    let wait = max(0.5, until.timeIntervalSince(now()))
    timer = Task { [weak self] in
      try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
      guard !Task.isCancelled else { return }
      self?.signal.yield()
    }
  }

  /// Runs the sender once and waits for it (the self-checks; the app uses `kick`).
  func runSenderNow() async {
    guard let runner else { return }
    let outcome = await runner.runDue()
    refreshCounts()
    switch outcome {
    case .left: await clearEverything(message: "You're no longer in the Improvement Program.", isError: false)
    case .authProblem: markAuthProblem()
    default: break
    }
  }

  /// What to send for one queued dictation, read from History when it is time.
  private func loadJob(_ e: ImproveEntry) async -> ImproveLoad {
    guard let history = historyProvider(), let item = history.items.first(where: { $0.id.uuidString.lowercased() == e.id }) else { return .skip }
    let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return .skip }
    var audio: URL?
    if !e.textOnly, history.hasRecording(item), let recordings = history.recordings {
      await history.waitForWrites()   // the clip is written on History's own queue
      if recordings.exists(item.audioKey) { audio = recordings.url(for: item.audioKey) }
    }
    let note = item.note?.trimmingCharacters(in: .whitespacesAndNewlines)
    // The correction: what it really said (only when it differs from what was typed, or the person said it was all good),
    // the language it really was, and the mistake tag.
    let mistake = item.mistake.flatMap { ImproveMistake(rawValue: $0) }
    var correct = item.correctText?.trimmingCharacters(in: .whitespacesAndNewlines)
    if let c = correct, c.isEmpty || (c == text && mistake != .ok) { correct = nil }
    if let c = correct, c.unicodeScalars.count > ImproveMeta.maxCorrectChars {
      correct = String(String.UnicodeScalarView(c.unicodeScalars.prefix(ImproveMeta.maxCorrectChars)))
    }
    let correctLang = item.trueLang?.trimmingCharacters(in: .whitespacesAndNewlines)
    let meta = ImproveMeta(id: e.id, date: ImproveWire.iso(item.date), lang: item.lang ?? "", mode: item.mode,
                           rawText: e.raw ?? text, finalText: text, engine: e.engine, appVersion: appVersion,
                           speechSeconds: item.speechSeconds, note: (note?.isEmpty == false) ? note : nil,
                           correctText: correct, correctLang: (correctLang?.isEmpty == false) ? correctLang : nil,
                           mistake: mistake?.rawValue, update: e.isUpdate)
    return .upload(meta, audio: audio)
  }

  // MARK: numbers

  private func refreshCounts() {
    let s = store.snapshot
    let ids = Set(s.sent)
    if ids != sentIds { sentIds = ids }
    if s.sentCount != sentCount { sentCount = s.sentCount }
    if s.pending.count != pendingCount { pendingCount = s.pending.count }
  }

  // MARK: previews

  /// A made-up state for `--preview-window` (`--preview-improve=off|on|paused`): no Keychain, no file, no real server.
  static func preview(history: HistoryStore) -> ImprovementProgram {
    let state = CommandLine.arguments.first { $0.hasPrefix("--preview-improve=") }.map { String($0.dropFirst("--preview-improve=".count)) } ?? "off"
    let p = ImprovementProgram(credentials: PreviewImproveCredentials(), store: ImproveStateStore(url: nil),
                               client: ImproveClient(baseURL: "https://improve.invalid"), defaults: nil, history: { nil },
                               appVersion: AppBridge.version, live: false)
    guard state != "off" else { p.loaded = true; return p }
    p.loaded = true
    p.setJoined(true)
    p.paused = state == "paused"
    p.updateGate()
    // The first rows of the sample history count as shared; one more is waiting.
    let rows = history.items.filter { !$0.isRerun }
    p.store.mutate { s in
      for item in rows.prefix(3) { s.sent.append(item.id.uuidString.lowercased()) }
      s.sentCount = 127
      if let waiting = rows.dropFirst(3).first {
        s.pending.append(ImproveEntry(id: waiting.id.uuidString.lowercased(), engine: "local", enqueued: Date(), notBefore: Date()))
      }
    }
    p.refreshCounts()
    return p
  }
}

/// A sign-in kept in memory only (previews and self-checks): the real Keychain is never touched.
final class PreviewImproveCredentials: ImproveCredentialStore, @unchecked Sendable {
  private let lock = NSLock()
  private var value: ImproveCredentials?
  init(_ initial: ImproveCredentials? = nil) { value = initial }
  func load() -> ImproveCredentials? { lock.lock(); defer { lock.unlock() }; return value }
  func save(_ c: ImproveCredentials) -> Bool { lock.lock(); value = c; lock.unlock(); return true }
  func clear() -> Bool { lock.lock(); value = nil; lock.unlock(); return true }
}

/// `justsayit://improve?code=XXXX`: the window opens on Settings with the join sheet and the code filled in.
@MainActor
enum ImproveActivation {
  static func handle(link url: URL) {
    let code = ImproveLink.code(from: url)
    MainWindowController.shared.present { model in
      model.page = .settings
      model.improve.openJoin(code: code)
    }
  }
}
