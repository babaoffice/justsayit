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
@MainActor
final class HistoryStore: ObservableObject {
  static let shared = HistoryStore(url: HistoryStore.defaultURL)
  static var defaultURL: URL { JSIPaths.supportDirectory.appendingPathComponent("history.json") }
  static let retentionKey = "historyRetention"

  @Published private(set) var items: [HistoryItem] = []
  @Published var retention: HistoryRetention {
    didSet {
      guard retention != oldValue else { return }
      if persistent { UserDefaults.standard.set(retention.rawValue, forKey: Self.retentionKey) }
      if retention == .memoryOnly { deleteFile() } else { prune(); save() }
    }
  }

  /// nil = nothing is ever written (previews and checks).
  private let url: URL?
  private let persistent: Bool
  private let queue = DispatchQueue(label: "JustSayIt.history", qos: .utility)
  private let now: () -> Date

  /// `url` nil keeps everything in memory only and never touches UserDefaults or the disk.
  init(url: URL?, retention: HistoryRetention? = nil, items: [HistoryItem] = [], now: @escaping () -> Date = Date.init) {
    self.url = url
    self.persistent = url != nil
    self.now = now
    if let retention {
      self.retention = retention
    } else if url != nil, let raw = UserDefaults.standard.string(forKey: Self.retentionKey), let r = HistoryRetention(rawValue: raw) {
      self.retention = r
    } else {
      self.retention = .forever
    }
    self.items = items.sorted { $0.date > $1.date }
    if url != nil { load() }
  }

  // MARK: the interface the app uses

  func add(text: String, lang: String?, mode: String, speechSeconds: Double, date: Date = Date()) {
    let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !clean.isEmpty else { return }
    items.append(HistoryItem(date: date, text: clean, lang: lang, mode: mode, speechSeconds: speechSeconds))
    items.sort { $0.date > $1.date }
    prune()
    save()
  }

  func latest(_ n: Int) -> [HistoryItem] { Array(items.prefix(max(0, n))) }

  func delete(id: UUID) {
    items.removeAll { $0.id == id }
    save()
  }

  func clearAll() {
    items.removeAll()
    save()
  }

  /// Waits until every pending write has reached the disk.
  func flush() { queue.sync {} }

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
    if retention == .memoryOnly { deleteFile(); return }
    guard let data = try? Data(contentsOf: url) else { return }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    guard let file = try? decoder.decode(FileFormat.self, from: data) else {
      // Unreadable: keep it aside (still private) instead of overwriting it with an empty list.
      let aside = url.deletingLastPathComponent().appendingPathComponent("history.unreadable.json")
      try? FileManager.default.removeItem(at: aside)
      try? FileManager.default.moveItem(at: url, to: aside)
      return
    }
    items = (file.items + items).sorted { $0.date > $1.date }
    if prune() { save() }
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
      try? PrivateFiles.writePrivate(String(decoding: data, as: UTF8.self), to: url)
    }
  }

  private func deleteFile() {
    guard let url else { return }
    queue.async { try? FileManager.default.removeItem(at: url) }
  }
}
