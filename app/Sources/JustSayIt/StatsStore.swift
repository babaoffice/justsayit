import Foundation
import JSICore

/// What one day added up to. No text, ever.
struct DayStat: Codable, Equatable {
  var day: String          // "2026-12-08", in the user's calendar
  var words: Int
  var speechSeconds: Double
  var count: Int
}

/// One square of the activity heatmap.
struct HeatCell: Equatable {
  var date: Date
  var words: Int
  var level: Int           // 0 (no dictation) ... 4
  var isFuture: Bool
}

struct StatsSummary: Equatable {
  var totalWords = 0
  var totalSpeechSeconds = 0.0
  var averageWPM = 0.0
  /// words / 40 wpm typing speed, minus the time spent speaking (never below 0).
  var timeSavedSeconds = 0.0
  var activeDays = 0
  var currentStreak = 0
  var longestStreak = 0
}

/// Pure calculations, so they can be checked without a window.
enum StatsMath {
  /// How fast a person types on average; the "time saved" formula divides the words by this.
  static let typingWPM = 40.0

  static func dayKey(_ date: Date, calendar: Calendar) -> String {
    let c = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
  }

  static func date(fromKey key: String, calendar: Calendar) -> Date? {
    let p = key.split(separator: "-").compactMap { Int($0) }
    guard p.count == 3 else { return nil }
    return calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
  }

  static func summary(_ days: [DayStat], today: Date, calendar: Calendar) -> StatsSummary {
    var s = StatsSummary()
    for d in days { s.totalWords += d.words; s.totalSpeechSeconds += d.speechSeconds }
    if s.totalSpeechSeconds >= 1 { s.averageWPM = Double(s.totalWords) / (s.totalSpeechSeconds / 60) }
    s.timeSavedSeconds = max(0, Double(s.totalWords) / typingWPM * 60 - s.totalSpeechSeconds)
    let active = days.filter { $0.count > 0 }.compactMap { date(fromKey: $0.day, calendar: calendar) }.sorted()
    s.activeDays = active.count
    let (current, longest) = streaks(active, today: today, calendar: calendar)
    s.currentStreak = current
    s.longestStreak = longest
    return s
  }

  /// `active` is sorted and has one date per active day. The current streak counts back from today, or from
  /// yesterday when today has no dictation yet (the streak is not lost until a whole day passes).
  static func streaks(_ active: [Date], today: Date, calendar: Calendar) -> (current: Int, longest: Int) {
    var longest = 0, run = 0
    var previous: Date?
    var lastRun = 0
    for d in active {
      // isDate(inSameDayAs:), not ==: where daylight saving starts at midnight (Havana, Beirut, Azores) the next
      // day's first moment is 01:00, so "previous + 1 day" and the day's own start differ by an hour.
      if let p = previous, let next = calendar.date(byAdding: .day, value: 1, to: p), calendar.isDate(next, inSameDayAs: d) {
        run += 1
      } else { run = 1 }
      longest = max(longest, run)
      lastRun = run
      previous = d
    }
    guard let last = previous else { return (0, 0) }
    let t = calendar.startOfDay(for: today)
    let yesterday = calendar.date(byAdding: .day, value: -1, to: t)
    let current = (calendar.isDate(last, inSameDayAs: t) || yesterday.map { calendar.isDate(last, inSameDayAs: $0) } == true) ? lastRun : 0
    return (current, longest)
  }

  /// Heatmap levels from the percentiles of the days that have words, so one huge day does not wash the rest out.
  static func thresholds(_ days: [DayStat]) -> [Int] {
    let v = days.map(\.words).filter { $0 > 0 }.sorted()
    guard !v.isEmpty else { return [1, 2, 3] }
    func at(_ p: Double) -> Int { v[min(v.count - 1, Int(Double(v.count - 1) * p))] }
    return [at(0.25), at(0.5), at(0.75)]
  }

  static func level(words: Int, thresholds t: [Int]) -> Int {
    guard words > 0 else { return 0 }
    return 1 + (words > t[0] ? 1 : 0) + (words > t[1] ? 1 : 0) + (words > t[2] ? 1 : 0)
  }

  /// `weeks` columns of 7 cells, Monday first, the last column holding today (cells after today are `isFuture`).
  static func heatColumns(_ days: [DayStat], weeks: Int, today: Date, calendar cal: Calendar) -> [[HeatCell]] {
    var cal = cal
    cal.firstWeekday = 2
    let byDay = Dictionary(days.map { ($0.day, $0.words) }, uniquingKeysWith: +)
    let t = cal.startOfDay(for: today)
    guard let thisWeek = cal.dateInterval(of: .weekOfYear, for: t)?.start,
          let first = cal.date(byAdding: .weekOfYear, value: -(weeks - 1), to: thisWeek) else { return [] }
    let th = thresholds(days)
    return (0..<weeks).map { w in
      (0..<7).map { d in
        let date = cal.date(byAdding: .day, value: w * 7 + d, to: first) ?? first
        let words = byDay[dayKey(date, calendar: cal)] ?? 0
        return HeatCell(date: date, words: words, level: level(words: words, thresholds: th), isFuture: date > t)
      }
    }
  }
}

/// Daily totals of what was dictated: how many words, how long it took to say them, how many dictations.
/// Saved to `stats.json` (mode 0600). It holds numbers only, never any text, and is kept separately from the history,
/// so clearing or limiting the history does not reset the stats.
@MainActor
final class StatsStore: ObservableObject {
  static let shared = StatsStore(url: JSIPaths.supportDirectory.appendingPathComponent("stats.json"))

  @Published private(set) var days: [DayStat] = []

  private let url: URL?
  private let calendar: Calendar
  private let queue = DispatchQueue(label: "JustSayIt.stats", qos: .utility)

  /// `url` nil keeps everything in memory (previews and checks).
  init(url: URL?, days: [DayStat] = [], calendar: Calendar = .autoupdatingCurrent) {
    self.url = url
    self.calendar = calendar
    self.days = days
    if url != nil { load() }
  }

  func record(words: Int, speechSeconds: Double, date: Date = Date()) {
    guard words > 0 || speechSeconds > 0 else { return }
    let key = StatsMath.dayKey(date, calendar: calendar)
    if let i = days.firstIndex(where: { $0.day == key }) {
      days[i].words += max(0, words)
      days[i].speechSeconds += max(0, speechSeconds)
      days[i].count += 1
    } else {
      days.append(DayStat(day: key, words: max(0, words), speechSeconds: max(0, speechSeconds), count: 1))
      days.sort { $0.day < $1.day }
    }
    save()
  }

  /// Forgets every total (the Settings page asks first).
  func reset() {
    days = []
    save()
  }

  func flush() { queue.sync {} }

  // MARK: values for the window

  var summary: StatsSummary { StatsMath.summary(days, today: Date(), calendar: calendar) }

  func heatColumns(weeks: Int) -> [[HeatCell]] {
    StatsMath.heatColumns(days, weeks: weeks, today: Date(), calendar: calendar)
  }

  // MARK: disk

  private struct FileFormat: Codable {
    var version = 1
    var days: [DayStat]
  }

  private func load() {
    guard let url else { return }
    let data: Data
    switch PrivateFiles.readCapped(url, maxBytes: 5 << 20) {
    case .missing: return
    case .tooLarge: PrivateFiles.moveAsideUnreadable(url); return
    case .data(let d): data = d
    }
    if let file = try? JSONDecoder().decode(FileFormat.self, from: data) {
      days = file.days.sorted { $0.day < $1.day }
    } else {
      // Unreadable: keep it aside instead of letting the next save overwrite it with an empty list.
      PrivateFiles.moveAsideUnreadable(url)
    }
  }

  private func save() {
    guard let url else { return }
    let snapshot = days
    queue.async {
      guard let data = try? JSONEncoder().encode(FileFormat(days: snapshot)) else { return }
      try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
      try? PrivateFiles.writePrivate(String(decoding: data, as: UTF8.self), to: url)
    }
  }
}

// MARK: - checks

/// `JustSayIt --check-stores`: scripted checks of the word count, the stats maths and the in-memory stores.
@MainActor
enum StoreChecks {
  static func run() -> [String] {
    var fails: [String] = []
    func check(_ ok: Bool, _ what: String) { if !ok { fails.append(what) } }

    check(WordCount.count("hello world") == 2, "two English words")
    check(WordCount.count("你好嗎") == 3, "three Chinese characters")
    check(WordCount.count("今日 meeting 三點") == 5, "mixed Cantonese and English")
    check(WordCount.count("don't stop-now") == 2, "apostrophe and hyphen stay in the word")
    check(WordCount.count("— …") == 0, "punctuation is not a word")
    check(WordCount.count("") == 0, "empty text")

    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "Asia/Hong_Kong")!
    let today = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 15))!
    func day(_ offset: Int, words: Int = 100, speech: Double = 30) -> DayStat {
      let d = cal.date(byAdding: .day, value: -offset, to: today)!
      return DayStat(day: StatsMath.dayKey(d, calendar: cal), words: words, speechSeconds: speech, count: 1)
    }

    // Streaks: today, yesterday, 2 days ago active; a gap; then a 5-day run.
    let a = [0, 1, 2, 5, 6, 7, 8, 9].map { day($0) }
    var s = StatsMath.summary(a, today: today, calendar: cal)
    check(s.currentStreak == 3, "current streak 3 (got \(s.currentStreak))")
    check(s.longestStreak == 5, "longest streak 5 (got \(s.longestStreak))")
    check(s.activeDays == 8, "active days 8")
    s = StatsMath.summary([1, 2].map { day($0) }, today: today, calendar: cal)
    check(s.currentStreak == 2, "streak survives a day without dictation yet (got \(s.currentStreak))")
    s = StatsMath.summary([3, 4].map { day($0) }, today: today, calendar: cal)
    check(s.currentStreak == 0 && s.longestStreak == 2, "streak is lost after a missed day")
    check(StatsMath.summary([], today: today, calendar: cal) == StatsSummary(), "empty stats")

    // Time saved and speed.
    s = StatsMath.summary([DayStat(day: "2026-12-08", words: 400, speechSeconds: 60, count: 1)], today: today, calendar: cal)
    check(abs(s.timeSavedSeconds - 540) < 0.001, "400 words in 60 s saves 540 s")
    check(abs(s.averageWPM - 400) < 0.001, "400 wpm")
    s = StatsMath.summary([DayStat(day: "2026-12-08", words: 10, speechSeconds: 60, count: 1)], today: today, calendar: cal)
    check(s.timeSavedSeconds == 0, "time saved never below 0")

    // Heatmap shape.
    let cols = StatsMath.heatColumns(a, weeks: 26, today: today, calendar: cal)
    check(cols.count == 26 && cols.allSatisfy { $0.count == 7 }, "26 columns of 7")
    check(cols.last?.contains { Calendar.current.isDate($0.date, inSameDayAs: today) || $0.isFuture == false } == true, "last column holds today")
    check(cols.flatMap { $0 }.filter { $0.level > 0 }.count == 8, "8 coloured cells")
    check(StatsMath.level(words: 0, thresholds: [1, 2, 3]) == 0 && StatsMath.level(words: 9, thresholds: [1, 2, 3]) == 4, "levels 0 and 4")

    // Daylight saving that starts at midnight (Havana: 8 Mar 2026, 00:00 -> 01:00) must not break a streak.
    var havana = Calendar(identifier: .gregorian)
    havana.timeZone = TimeZone(identifier: "America/Havana")!
    let hToday = havana.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 12))!
    let hDays = ["2026-03-06", "2026-03-07", "2026-03-08", "2026-03-09", "2026-03-10"]
      .map { DayStat(day: $0, words: 100, speechSeconds: 30, count: 1) }
    let hs = StatsMath.summary(hDays, today: hToday, calendar: havana)
    check(hs.currentStreak == 5 && hs.longestStreak == 5, "streak crosses a midnight DST change (got \(hs.currentStreak)/\(hs.longestStreak))")
    let hs2 = StatsMath.summary([hDays[2]], today: havana.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 12))!, calendar: havana)
    check(hs2.currentStreak == 1, "the DST day counts as yesterday (got \(hs2.currentStreak))")

    // Word counts: Hangul by spaces, Thai-like scripts by clusters / 5, CJK per character.
    check(WordCount.count("안녕하세요 반갑습니다") == 2, "Korean counts space-separated words")
    check(WordCount.count(String(repeating: "กา", count: 10)) == 4, "Thai: 20 clusters / 5 = 4")
    check(WordCount.count("hello สวัสดี") == 2, "Thai mixed with English")
    check(WordCount.count("こんにちは") == 5 && WordCount.count("漢字") == 2, "kana and Han stay one per character")

    // Stores on disk (a temporary folder, never the real one): Time Machine exclusion, leftovers, unreadable files.
    let tdir = FileManager.default.temporaryDirectory.appendingPathComponent("jsi-check-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: tdir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: tdir) }
    let hfile = tdir.appendingPathComponent("history.json")
    let dh = HistoryStore(url: hfile, retention: .forever)
    dh.add(text: "private words", lang: "en", mode: "spoken", speechSeconds: 1)
    dh.flush()
    let excluded = (try? hfile.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup
    check(excluded == true, "history.json is excluded from backups")
    check(((try? FileManager.default.attributesOfItem(atPath: hfile.path))?[.posixPermissions] as? Int) == 0o600, "history.json mode 0600")
    // Unreadable files are kept, never replaced; clearAll removes them and stale temp files.
    for round in 0..<2 {
      try? Data("{broken \(round)".utf8).write(to: hfile)
      _ = HistoryStore(url: hfile, retention: .forever)
    }
    let names = Set((try? FileManager.default.contentsOfDirectory(atPath: tdir.path)) ?? [])
    check(names.filter { $0.hasPrefix("history.unreadable") }.count == 2, "a second unreadable file does not replace the first")
    try? Data("x".utf8).write(to: tdir.appendingPathComponent(".history.json.abc123.tmp"))
    let dh2 = HistoryStore(url: hfile, retention: .forever)
    dh2.clearAll()
    dh2.flush()
    let after = (try? FileManager.default.contentsOfDirectory(atPath: tdir.path)) ?? []
    check(!after.contains { $0.hasPrefix("history.unreadable") || $0.hasSuffix(".tmp") }, "clearAll removes unreadable and temp leftovers (left: \(after))")
    let sfile = tdir.appendingPathComponent("stats.json")
    for round in 0..<2 {
      try? Data("nope \(round)".utf8).write(to: sfile)
      _ = StatsStore(url: sfile)
    }
    let sn = (try? FileManager.default.contentsOfDirectory(atPath: tdir.path)) ?? []
    check(sn.filter { $0.hasPrefix("stats.unreadable") }.count == 2 && !sn.contains("stats.json"), "corrupt stats.json is kept aside, twice")

    // Recordings live and die with their history rows (temporary folder, never the real one).
    let rdir = tdir.appendingPathComponent("rec-check")
    let rstore = RecordingStore(directory: rdir.appendingPathComponent("recordings"))
    let rfile = rdir.appendingPathComponent("history.json")
    try? FileManager.default.createDirectory(at: rdir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let beep: [Float] = (0..<16000).map { 0.3 * Float(sin(Double($0) * 0.05)) }
    // Retention found as "memory only" at launch (not chosen in Settings): the saved history and its clips stay untouched.
    do {
      let mdir = tdir.appendingPathComponent("mem-launch")
      try? FileManager.default.createDirectory(at: mdir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let mstore = RecordingStore(directory: mdir.appendingPathComponent("recordings"))
      let mfile = mdir.appendingPathComponent("history.json")
      let m1 = HistoryStore(url: mfile, retention: .forever, recordings: mstore, keepRecordings: true)
      let kept = m1.add(text: "kept", lang: "en", mode: "spoken", speechSeconds: 1)!
      m1.attachRecording(samples: beep, to: kept); m1.flush()
      let m2 = HistoryStore(url: mfile, retention: .memoryOnly, recordings: mstore, keepRecordings: true)
      _ = m2.add(text: "new", lang: "en", mode: "spoken", speechSeconds: 1); m2.delete(id: m2.items[0].id); m2.flush()
      check(mstore.ids().contains(kept) && FileManager.default.fileExists(atPath: mfile.path),
            "memory only at launch never deletes the saved history or its recordings")
      m2.retention = .forever; m2.flush()
      check(m2.items.contains { $0.id == kept } && mstore.ids().contains(kept), "switching back loads the saved history first")
    }
    let rh = HistoryStore(url: rfile, retention: .forever, recordings: rstore, keepRecordings: true)
    let first = rh.add(text: "first", lang: "en", mode: "spoken", speechSeconds: 1)!
    rh.attachRecording(samples: beep, to: first)
    rh.flush()
    check(rstore.ids() == [first] && rh.recordingIds == [first], "a dictation's audio is saved under its history id")
    check(((try? FileManager.default.attributesOfItem(atPath: rstore.url(for: first).path))?[.posixPermissions] as? Int) == 0o600, "recording mode 0600")
    let rerun = rh.add(text: "first again", lang: "yue", mode: "written", speechSeconds: 1, rerunOf: first)!
    check(rh.items.first { $0.id == rerun }.map(rh.hasRecording) == true, "a re-run row plays the original's audio")
    rh.delete(id: first); rh.flush()
    check(rstore.ids() == [first], "the clip stays while a re-run row still uses it")
    rh.delete(id: rerun); rh.flush()
    check(rstore.ids().isEmpty && rh.recordingIds.isEmpty, "deleting the last row deletes the clip")
    rh.keepRecordings = false
    let noRec = rh.add(text: "second", lang: "en", mode: "spoken", speechSeconds: 1)!
    rh.attachRecording(samples: beep, to: noRec); rh.flush()
    check(rstore.ids().isEmpty, "Keep recordings off: nothing is saved")
    rh.keepRecordings = true
    let third = rh.add(text: "third", lang: "en", mode: "spoken", speechSeconds: 1)!
    rh.attachRecording(samples: beep, to: third); rh.flush()
    check(rstore.ids() == [third], "Keep recordings back on: saved again")
    rh.clearAll(); rh.flush()
    check(rstore.ids().isEmpty, "Clear all deletes every recording")
    // Old rows: a shorter retention takes their audio with them.
    let old = rh.add(text: "old", lang: "en", mode: "spoken", speechSeconds: 1, date: Date().addingTimeInterval(-10 * 86400))!
    rh.attachRecording(samples: beep, to: old); rh.flush()
    rh.retention = .days7; rh.flush()
    check(rstore.ids().isEmpty && rh.items.isEmpty, "7-day retention deletes the old row and its clip")
    // Memory-only history keeps no audio either.
    let realRetention = UserDefaults.standard.string(forKey: HistoryStore.retentionKey)
    rh.retention = .memoryOnly
    check(UserDefaults.standard.string(forKey: HistoryStore.retentionKey) == realRetention,
          "a test store never changes the real Retention setting")
    let mem = rh.add(text: "memory", lang: "en", mode: "spoken", speechSeconds: 1)!
    rh.attachRecording(samples: beep, to: mem); rh.flush()
    check(rstore.ids().isEmpty, "memory-only history saves no audio")
    // Orphans (no row owns them) are swept at launch ...
    let orphan = UUID()
    try? rstore.save(samples: beep, id: orphan)
    _ = HistoryStore(url: rfile, retention: .forever, recordings: rstore).flush()
    check(rstore.ids().isEmpty, "a clip no history row owns is removed at launch")
    // ... but never when the history file could not be read (a damaged file must not cost the user their audio).
    try? rstore.save(samples: beep, id: orphan)
    try? Data("{broken".utf8).write(to: rfile)
    let damaged = HistoryStore(url: rfile, retention: .forever, recordings: rstore)
    damaged.pruneExpired(); damaged.flush()
    check(rstore.ids() == [orphan], "unreadable history: recordings are kept")
    rstore.deleteAll()

    // Notes on rows (for the test set): old files decode, and notes persist, clear and stay with their own row.
    let nfile = tdir.appendingPathComponent("notes-history.json")
    let oldJSON = """
      {"version":1,"items":[{"id":"6F0F1E36-2B7A-4C55-9D3B-8D5C7B3E8A11","date":"2026-12-01T08:30:00Z","text":"old row","lang":"yue","mode":"spoken","speechSeconds":2.5}]}
      """
    try? Data(oldJSON.utf8).write(to: nfile)
    let nh = HistoryStore(url: nfile, retention: .forever)
    check(nh.items.count == 1 && nh.items[0].text == "old row", "an old history.json without notes still loads")
    check(nh.items[0].trueLang == nil && nh.items[0].correctText == nil && nh.items[0].note == nil
          && nh.items[0].annotatedAt == nil && !nh.items[0].hasAnnotation, "an old row has no note")
    let rowId = nh.items[0].id
    let when = Date(timeIntervalSince1970: 1_800_000_000)
    check(nh.annotate(id: rowId, trueLang: "yue", correctText: "  new text ", note: " ChatDaddy was dropped ", at: when), "annotate finds the row")
    check(nh.items[0].trueLang == "yue" && nh.items[0].correctText == "new text" && nh.items[0].note == "ChatDaddy was dropped"
          && nh.items[0].annotatedAt == when && nh.annotatedItems.count == 1, "a note is stored (trimmed)")
    nh.flush()
    let nh2 = HistoryStore(url: nfile, retention: .forever)
    check(nh2.items.first.map { $0.trueLang == "yue" && $0.correctText == "new text" && $0.note == "ChatDaddy was dropped"
                                  && $0.annotatedAt == when } == true, "a note survives a restart")
    let again = nh2.add(text: "run again", lang: "zh", mode: "spoken", speechSeconds: 1, rerunOf: rowId)!
    check(nh2.items.first { $0.id == again }?.hasAnnotation == false, "a re-run row does not inherit the note")
    check(!nh2.annotate(id: UUID(), trueLang: "en", correctText: nil, note: nil), "annotate on an unknown row does nothing")
    nh2.annotate(id: rowId, trueLang: "  ", correctText: "", note: nil)
    check(nh2.annotatedItems.isEmpty, "a note with nothing in it clears the row")
    nh2.annotate(id: rowId, trueLang: "mixed", correctText: nil, note: nil)
    check(nh2.clearAnnotation(id: rowId) && nh2.annotatedItems.isEmpty, "clear removes the note")
    nh2.flush()
    let nh3 = HistoryStore(url: nfile, retention: .forever)
    check(nh3.items.count == 2 && nh3.annotatedItems.isEmpty, "a cleared note stays cleared after a restart")
    let rawNotes = (try? String(contentsOf: nfile, encoding: .utf8)) ?? ""
    check(!rawNotes.contains("trueLang") && !rawNotes.contains("annotatedAt"), "a row without a note writes no note keys")
    nh3.clearAll(); nh3.flush()

    // In-memory stores never touch the disk.
    let st = StatsStore(url: nil, calendar: cal)
    st.record(words: 50, speechSeconds: 20, date: today)
    st.record(words: 30, speechSeconds: 10, date: today)
    check(st.days.count == 1 && st.days[0].words == 80 && st.days[0].count == 2, "record adds up per day")
    let h = HistoryStore(url: nil, retention: .days7, now: { today })
    h.add(text: "recent", lang: "en", mode: "spoken", speechSeconds: 2, date: today)
    h.add(text: "old", lang: "en", mode: "spoken", speechSeconds: 2, date: cal.date(byAdding: .day, value: -9, to: today)!)
    check(h.items.map(\.text) == ["recent"], "7 days retention prunes on add")
    h.retention = .forever
    h.add(text: "old", lang: "en", mode: "spoken", speechSeconds: 2, date: cal.date(byAdding: .day, value: -9, to: today)!)
    check(h.items.count == 2 && h.items[0].text == "recent", "newest first, forever keeps old")
    h.delete(id: h.items[0].id)
    check(h.items.count == 1, "delete")
    h.clearAll()
    check(h.latest(5).isEmpty, "clear all")
    for r in NewsChecks.run() where !r.ok { fails.append(r.name) }   // news feed, fetch gate, first-run tour (NewsChecks.swift)

    fails += ImproveChecks.run()   // the Improvement Program (mocked server, fake Keychain, temporary files)
    fails += DiagChecks.run()   // crash and error reports: redaction, the log file, the queue (mocked server, temporary files)
    return fails
  }
}
