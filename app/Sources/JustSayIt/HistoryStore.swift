import Foundation
import JSICore

/// One dictation result in the history.
struct HistoryItem: Identifiable, Codable, Equatable {
  var id = UUID()
  var date: Date
  var text: String
  var lang: String?
  var mode: String
  var speechSeconds: Double
  /// Set on a "Run again" result: the id of the dictation whose recording it was made from (its audio is shared).
  var rerunOf: UUID?
  // A note Kenny makes on a row (for a test set of mistakes). All optional, so an old `history.json` decodes unchanged.
  // It belongs to this row only: a "Run again" result is a new row and starts without one.
  /// What language it really was: yue, zh, en or mixed.
  var trueLang: String?
  /// What it should have said.
  var correctText: String?
  /// A one-line comment.
  var note: String?
  /// What went wrong, one of `ImproveMistake`'s raw values (wrong_word, missed_word, ...).
  var mistake: String?
  var annotatedAt: Date?

  /// The id the saved audio is stored under: this row's own, or the original's for a re-run.
  var audioKey: UUID { rerunOf ?? id }
  var isRerun: Bool { rerunOf != nil }
  /// True when this row has a note.
  var hasAnnotation: Bool { annotatedAt != nil || trueLang != nil || correctText != nil || note != nil || mistake != nil }
}

/// The languages a note can say a row really was.
enum AnnotationLanguage {
  static let options: [(code: String, label: String)] = [("yue", "Cantonese"), ("zh", "Mandarin"), ("en", "English"), ("mixed", "Mixed")]

  static func label(_ code: String?) -> String? { options.first { $0.code == code }?.label }
}

/// How long results are kept.
enum HistoryRetention: String, CaseIterable, Identifiable {
  case memoryOnly, days7, days30, forever

  var id: String { rawValue }

  var label: String {
    switch self {
    case .memoryOnly: return "Don't save (memory only)"
    case .days7: return "7 days"
    case .days30: return "30 days"
    case .forever: return "Forever (this Mac only)"
    }
  }

  /// Shortest first: a switch to a lower rank can delete results.
  var rank: Int {
    switch self {
    case .memoryOnly: return 0
    case .days7: return 1
    case .days30: return 2
    case .forever: return 3
    }
  }

  /// nil = no age limit.
  var days: Int? {
    switch self {
    case .days7: return 7
    case .days30: return 30
    default: return nil
    }
  }
}

/// The results of past dictations, newest first.
///
/// - Saved to `~/Library/Application Support/JustSayIt/history.json` (mode 0600, atomic writes), on this Mac only:
///   never synced, never uploaded, and the text is never written to a log.
/// - `retention` decides how long: `memoryOnly` keeps results until the app quits and deletes the file; 7 / 30 days
///   prune older results on launch and on every add; `forever` is the default.
/// - Disk writes happen on a background queue; `flush()` waits for them (call it before quitting).
/// - Recordings (`RecordingStore`, on by default, `keepRecordings`) live and die with their history row: same retention,
///   deleted with the row, with Clear all, and by `syncRecordings()` for anything no row owns. Nothing is saved for a
///   dictation that is not saved here (a password field, memory-only history).
/// - The file is excluded from Time Machine / backups (it is the user's own words; retention must not be defeated by
///   old backups). `pruneExpired()` runs when the window opens and every hour, so a 7 / 30 day limit holds while the
///   app runs for weeks.
@MainActor
final class HistoryStore: ObservableObject {
  static let shared = HistoryStore(url: HistoryStore.defaultURL, recordings: .defaultStore, settings: .standard)
  static var defaultURL: URL { JSIPaths.supportDirectory.appendingPathComponent("history.json") }
  static let retentionKey = "historyRetention"
  static let keepRecordingsKey = "keepRecordings"

  @Published private(set) var items: [HistoryItem] = []
  @Published var retention: HistoryRetention {
    didSet {
      guard retention != oldValue else { return }
      settings?.set(retention.rawValue, forKey: Self.retentionKey)
      if retention == .memoryOnly { deleteFile(); deleteAllRecordings(); return }
      if diskNotLoaded { diskNotLoaded = false; load() }   // the file left alone at launch comes back first
      prune(); save(); syncRecordings()
    }
  }
  /// Save the audio of every dictation next to its history row (default on). Turning it off only stops new
  /// recordings; `deleteAllRecordings()` removes the ones already saved.
  @Published var keepRecordings: Bool {
    didSet {
      guard keepRecordings != oldValue else { return }
      settings?.set(keepRecordings, forKey: Self.keepRecordingsKey)
    }
  }
  /// The history rows' audio keys that have a saved recording right now.
  @Published private(set) var recordingIds: Set<UUID> = []
  /// nil = no recordings at all (previews and checks).
  let recordings: RecordingStore?

  /// Called with the ids of rows the user deleted on purpose (one row, or Clear all), before they are gone. The Improvement
  /// Program uses it to take their copies off the server. Not called for retention pruning.
  var onUserDelete: (([UUID]) -> Void)?

  /// Called with the id of a row whose note the user just saved or cleared. The Improvement Program uses it to send the
  /// correction again for a row that is already shared.
  var onAnnotate: ((UUID) -> Void)?

  /// nil = nothing is ever written (previews and checks).
  private let url: URL?
  private let persistent: Bool
  /// True while history.json was left unread (Retention was memory only at launch). Nothing on disk may be swept then:
  /// the rows that own those recordings were never loaded.
  private var diskNotLoaded = false
  /// Where the Retention and Keep recordings choices are kept: `.standard` for the app's own store only. Test and
  /// self-check stores get nil, so they can never change the user's settings (a self-check run inside a bundle with the
  /// app's identifier once set the real Retention to "memory only", and the next launch deleted the history).
  private let settings: UserDefaults?
  private let queue = DispatchQueue(label: "JustSayIt.history", qos: .utility)
  private let now: () -> Date
  private var pruneTimer: Timer?
  /// History file was unreadable or too big: never delete recordings "nobody owns" then.
  private var loadFailed = false

  /// Files read from disk larger than this are not trusted (a real history is far smaller).
  nonisolated static let maxFileBytes = 20 << 20

  /// `url` nil keeps everything in memory only and never touches UserDefaults or the disk.
  init(url: URL?, retention: HistoryRetention? = nil, items: [HistoryItem] = [], recordings: RecordingStore? = nil,
       recordingIds: Set<UUID> = [], keepRecordings: Bool? = nil, settings: UserDefaults? = nil,
       now: @escaping () -> Date = Date.init) {
    self.url = url
    self.settings = settings
    self.recordings = recordings
    self.recordingIds = recordingIds
    if let keepRecordings {
      self.keepRecordings = keepRecordings
    } else if let v = settings?.object(forKey: Self.keepRecordingsKey) as? Bool {
      self.keepRecordings = v
    } else {
      self.keepRecordings = true
    }
    self.persistent = url != nil
    self.now = now
    if let retention {
      self.retention = retention
    } else if let raw = settings?.string(forKey: Self.retentionKey), let r = HistoryRetention(rawValue: raw) {
      self.retention = r
    } else {
      self.retention = .forever
    }
    self.items = items.sorted { $0.date > $1.date }
    if url != nil {
      load()
      if let recordings, !loadFailed, retention != .memoryOnly {   // memory only at launch: touch no files
        self.recordingIds = recordings.ids()
        syncRecordings()
      }
      // Hourly, so retention holds in an app that stays open for weeks. Only for a real (on-disk) store.
      let t = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.pruneExpired() }
      }
      t.tolerance = 60
      RunLoop.main.add(t, forMode: .common)
      pruneTimer = t
    }
  }

  deinit { pruneTimer?.invalidate() }

  // MARK: the interface the app uses

  /// Adds a result and returns its id (nil when the text is empty). `rerunOf` marks a "Run again" result.
  @discardableResult
  func add(text: String, lang: String?, mode: String, speechSeconds: Double, date: Date = Date(), rerunOf: UUID? = nil) -> UUID? {
    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty else { return nil }
    let item = HistoryItem(date: date, text: clean, lang: lang, mode: mode, speechSeconds: speechSeconds, rerunOf: rerunOf)
    items.append(item)
    items.sort { $0.date > $1.date }
    if prune() { syncRecordings() }
    save()
    return item.id
  }

  // MARK: recordings

  /// True when this row has a saved recording to play or run again.
  func hasRecording(_ item: HistoryItem) -> Bool { recordingIds.contains(item.audioKey) }

  func recordingURL(for item: HistoryItem) -> URL? { hasRecording(item) ? recordings?.url(for: item.audioKey) : nil }

  /// Saves the 16 kHz mono audio of the dictation `id` (already added with `add`). Does nothing when recordings are
  /// off, history is memory-only, or there is no store (preview). The encoding runs on the write queue.
  func attachRecording(samples: [Float], to id: UUID) {
    guard keepRecordings, retention != .memoryOnly, let recordings, items.contains(where: { $0.id == id }) else { return }
    recordingIds.insert(id)
    queue.async { [weak self] in
      do { try recordings.save(samples: samples, id: id) } catch {
        Task { @MainActor [weak self] in self?.recordingIds.remove(id) }   // no clip: no Play button
      }
    }
  }

  /// Number of saved recordings and their size on disk (for the Settings line).
  func recordingUsage() -> (count: Int, bytes: Int) {
    guard let recordings else { return (recordingIds.count, 0) }
    queue.sync {}   // pending writes first
    return (recordings.ids().count, recordings.totalBytes())
  }

  /// Deletes every saved recording (history rows stay, without Play).
  func deleteAllRecordings() {
    recordingIds = []
    guard let recordings else { return }
    queue.async { recordings.deleteAll() }
  }

  /// Deletes the recordings no history row owns any more (after a delete, a prune, Clear all), on the write queue so
  /// it comes after any clip still being written.
  private func syncRecordings() {
    guard let recordings, !loadFailed, !diskNotLoaded else { return }
    let keep = Set(items.map(\.audioKey))
    recordingIds.formIntersection(keep)
    queue.async { recordings.sweep(keeping: keep) }
  }

  // MARK: notes (test set)

  /// Saves a note on the row `id`. Empty values count as not set; with nothing set the note is cleared.
  /// Returns false when there is no such row.
  @discardableResult
  func annotate(id: UUID, trueLang: String?, correctText: String?, note: String?, mistake: String? = nil, at date: Date = Date()) -> Bool {
    guard let i = items.firstIndex(where: { $0.id == id }) else { return false }
    func clean(_ s: String?) -> String? {
      let t = s?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return t.isEmpty ? nil : t
    }
    let lang = clean(trueLang), correct = clean(correctText), comment = clean(note), tag = clean(mistake)
    guard lang != nil || correct != nil || comment != nil || tag != nil else { return clearAnnotation(id: id) }
    items[i].trueLang = lang
    items[i].correctText = correct
    items[i].note = comment
    items[i].mistake = tag
    items[i].annotatedAt = date
    save()
    onAnnotate?(id)
    return true
  }

  /// Removes the note of the row `id`. Returns false when there is no such row.
  @discardableResult
  func clearAnnotation(id: UUID) -> Bool {
    guard let i = items.firstIndex(where: { $0.id == id }) else { return false }
    items[i].trueLang = nil
    items[i].correctText = nil
    items[i].note = nil
    items[i].mistake = nil
    items[i].annotatedAt = nil
    save()
    onAnnotate?(id)
    return true
  }

  /// The rows that have a note.
  var annotatedItems: [HistoryItem] { items.filter(\.hasAnnotation) }

  func latest(_ n: Int) -> [HistoryItem] { Array(items.prefix(max(0, n))) }

  func delete(id: UUID) {
    onUserDelete?([id])
    items.removeAll { $0.id == id }
    save()
    syncRecordings()   // a clip goes with its row (a re-run row keeps the original's clip until it goes too)
  }

  func clearAll() {
    onUserDelete?(items.map(\.id))
    items.removeAll()
    save()
    deleteLeftovers()
    deleteAllRecordings()   // not only the ones this list knew about
  }

  /// How many results a switch to `r` would delete (older than its limit; for memory-only, the saved copy on disk
  /// goes and nothing is dropped from memory, so this is 0 there: ask `savedCount` for that).
  func resultsOlderThan(_ r: HistoryRetention) -> Int {
    guard let days = r.days, let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: now()) else { return 0 }
    return items.filter { $0.date < cutoff }.count
  }

  /// Applies the retention now: drops results that have become too old and saves when anything was dropped.
  /// Called when the window opens and by the hourly timer.
  func pruneExpired() {
    if prune() { save() }
    syncRecordings()
  }

  /// Waits until every pending write has reached the disk.
  func flush() { queue.sync {} }

  /// Returns once the writes queued so far (a recording being encoded, the history file) are done, without blocking a thread.
  func waitForWrites() async {
    await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in queue.async { c.resume() } }
  }

  // MARK: retention

  /// Drops results older than the retention allows. Returns true when something was dropped.
  @discardableResult
  private func prune() -> Bool {
    guard let days = retention.days,
          let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: now()) else { return false }
    let before = items.count
    items.removeAll { $0.date < cutoff }
    return items.count != before
  }

  // MARK: disk

  private struct FileFormat: Codable {
    var version = 1
    var items: [HistoryItem]
  }

  private func load() {
    guard let url else { return }
    // Memory only: choosing it in Settings deletes the file at once. A file still here at launch means the setting changed
    // some other way, so it is left alone (never deleted on launch) and simply not loaded.
    if retention == .memoryOnly { diskNotLoaded = true; return }
    let data: Data
    switch PrivateFiles.readCapped(url, maxBytes: Self.maxFileBytes) {
    case .missing: return
    case .tooLarge: loadFailed = true; moveAsideUnreadable(url); return
    case .data(let d): data = d
    }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    guard let file = try? decoder.decode(FileFormat.self, from: data) else {
      loadFailed = true
      moveAsideUnreadable(url)
      return
    }
    items = (file.items + items).sorted { $0.date > $1.date }
    if prune() { save() }
  }

  /// Unreadable: keep it aside (still private) instead of overwriting it with an empty list.
  private func moveAsideUnreadable(_ url: URL) {
    PrivateFiles.moveAsideUnreadable(url)   // never replaces an earlier unreadable copy (timestamp suffix)
  }

  private func save() {
    guard let url, retention != .memoryOnly else { return }
    let snapshot = items
    queue.async {
      let encoder = JSONEncoder()
      encoder.dateEncodingStrategy = .iso8601
      guard let data = try? encoder.encode(FileFormat(items: snapshot)) else { return }
      try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
      try? PrivateFiles.writePrivate(String(decoding: data, as: UTF8.self), to: url, excludeFromBackup: true)
    }
  }

  /// Memory-only: the file, and anything it left behind, goes.
  private func deleteFile() {
    guard let url else { return }
    queue.async {
      try? FileManager.default.removeItem(at: url)
      Self.removeLeftovers(besides: url)
    }
  }

  /// `history.unreadable.json` and stale `.history.json.*.tmp` files (a write that was cut short) next to the history.
  /// Runs on the write queue, so it never races a write in progress.
  private func deleteLeftovers() {
    guard let url else { return }
    queue.async { Self.removeLeftovers(besides: url) }
  }

  private nonisolated static func removeLeftovers(besides url: URL) {
    let dir = url.deletingLastPathComponent()
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
    let tmpPrefix = ".\(url.lastPathComponent)."
    let unreadablePrefix = url.deletingPathExtension().lastPathComponent + ".unreadable"   // history.unreadable[-<time>].json
    for n in names where (n.hasPrefix(unreadablePrefix) && n.hasSuffix(".json")) || (n.hasPrefix(tmpPrefix) && n.hasSuffix(".tmp")) {
      unlink(dir.appendingPathComponent(n).path)   // unlink: a symlink with such a name is removed, never followed
    }
  }
}
