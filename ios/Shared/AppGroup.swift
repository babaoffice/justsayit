import Foundation

// What the app and the keyboard share through the App Group: the latest dictation result, and what the app is doing
// right now (so the keyboard can show "Recording" with a Stop button). Plain JSON files, written atomically.
// Darwin notifications tell the other side to look (they carry no data, and the keyboard needs no network for it).

enum AppGroup {
  /// Must match the entitlement of both targets (project.yml). Placeholder, easy to change in one place.
  static let id = "group.com.kennylim.justsayit"

  /// The shared folder. nil when the entitlement is missing (an unsigned build): the callers then use `directory`,
  /// which falls back to a private folder, so the app still works (the keyboard just cannot see its results).
  static var containerURL: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) }

  static var isShared: Bool { containerURL != nil }

  static var directory: URL {
    let base = containerURL
      ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("JustSayItShared")
    try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    return base
  }

  /// The URL the keyboard opens to start a dictation in the app.
  static let dictateURL = URL(string: "justsayit://dictate")!
}

/// One finished dictation.
struct DictationResult: Codable, Identifiable, Equatable {
  var id: UUID = UUID()
  var text: String
  var date: Date = Date()
  /// "yue", "zh", "en", ... as the recogniser reported it.
  var lang: String = ""
  /// True when the keyboard (or the user) has already inserted it; the keyboard then shows it dimmed.
  var inserted: Bool = false
  /// How it was made: "device", "cloud".
  var via: String = "device"
  /// Where the dictation started: "app" or "keyboard".
  var source: String = "app"
}

/// What the app is doing, for the keyboard.
///
/// The "dictation session" is the app keeping the microphone open in the background (audio background mode), so the
/// keyboard can start and stop recording without switching apps. While `session` is true the keyboard's mic button
/// sends `Darwin.startRequested` / `Darwin.stopRequested`; otherwise it opens the app (`AppGroup.dictateURL`).
struct DictationState: Codable, Equatable {
  enum Phase: String, Codable { case idle, recording, transcribing }
  var session = false
  var phase: Phase = .idle
  /// 0...1, the live microphone level while recording (for the keyboard's meter).
  var level: Float = 0
  /// When the session closes by itself if nobody dictates (nil: no session).
  var sessionEnds: Date?
  /// Refreshed about once a second while a session is open. The keyboard ignores a state older than a few seconds
  /// (the app was killed), so a crash can never leave "Recording" on screen for ever.
  var updated: Date = Date()

  var isFresh: Bool { Date().timeIntervalSince(updated) < 4 }
  /// The keyboard may use the mic button as start / stop.
  var isLive: Bool { session && isFresh }
}

enum SharedStore {
  private static var latestURL: URL { AppGroup.directory.appendingPathComponent("latest.json") }
  private static var stateURL: URL { AppGroup.directory.appendingPathComponent("state.json") }

  private static var encoder: JSONEncoder {
    let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e
  }
  private static var decoder: JSONDecoder {
    let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
  }

  static func latest() -> DictationResult? {
    guard let data = try? Data(contentsOf: latestURL) else { return nil }
    return try? decoder.decode(DictationResult.self, from: data)
  }

  static func saveLatest(_ r: DictationResult) {
    guard let data = try? encoder.encode(r) else { return }
    try? data.write(to: latestURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    Darwin.post(Darwin.resultChanged)
  }

  static func state() -> DictationState {
    guard let data = try? Data(contentsOf: stateURL), let s = try? decoder.decode(DictationState.self, from: data) else {
      return DictationState()
    }
    return s
  }

  static func saveState(_ s: DictationState) {
    guard let data = try? encoder.encode(s) else { return }
    try? data.write(to: stateURL, options: [.atomic])
    Darwin.post(Darwin.stateChanged)
  }

  static func markInserted(_ id: UUID) {
    guard var r = latest(), r.id == id else { return }
    r.inserted = true
    guard let data = try? encoder.encode(r) else { return }
    try? data.write(to: latestURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }
}

/// Darwin notifications: process-to-process pings with no payload. Names are scoped to the App Group.
enum Darwin {
  static let resultChanged = "\(AppGroup.id).result"
  static let stateChanged = "\(AppGroup.id).state"
  /// Keyboard -> app: "start recording" / "stop recording and transcribe".
  static let startRequested = "\(AppGroup.id).start"
  static let stopRequested = "\(AppGroup.id).stop"

  static func post(_ name: String) {
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(name as CFString), nil, nil, true)
  }
}

/// Calls `handler` (on the main queue) whenever the named Darwin notification arrives, until it is released.
final class DarwinObserver {
  private let name: String
  private let handler: () -> Void

  init(_ name: String, handler: @escaping () -> Void) {
    self.name = name
    self.handler = handler
    let me = Unmanaged.passUnretained(self).toOpaque()
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), me, { _, observer, _, _, _ in
      guard let observer else { return }
      let o = Unmanaged<DarwinObserver>.fromOpaque(observer).takeUnretainedValue()
      DispatchQueue.main.async { o.handler() }
    }, name as CFString, nil, .deliverImmediately)
  }

  deinit {
    CFNotificationCenterRemoveObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                       Unmanaged.passUnretained(self).toOpaque(), CFNotificationName(name as CFString), nil)
  }
}
