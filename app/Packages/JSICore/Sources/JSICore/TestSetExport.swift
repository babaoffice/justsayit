import Foundation

/// One annotated history row, ready to be written into a test set. No UI and no history store in here, so the
/// export can be tested with a temporary folder.
public struct TestSetItem: Equatable, Sendable {
  public var id: UUID
  public var date: Date
  public var mode: String
  /// The language the app thought it heard (`lang` of the history row).
  public var detectedLang: String?
  /// What it really was: yue, zh, en, mixed (nil = not said).
  public var trueLang: String?
  /// What the app wrote.
  public var text: String
  public var correctText: String?
  public var note: String?
  public var speechSeconds: Double
  /// The saved recording to copy, when the row has one.
  public var audioURL: URL?

  public init(id: UUID, date: Date, mode: String, detectedLang: String?, trueLang: String?, text: String,
              correctText: String?, note: String?, speechSeconds: Double, audioURL: URL?) {
    self.id = id; self.date = date; self.mode = mode; self.detectedLang = detectedLang; self.trueLang = trueLang
    self.text = text; self.correctText = correctText; self.note = note; self.speechSeconds = speechSeconds
    self.audioURL = audioURL
  }
}

/// Writes `JustSayIt-testset-<yyyy-MM-dd-HHmm>/` with `items.jsonl` (one line per annotated row) and `audio/<id>.m4a`.
public enum TestSetExporter {
  public static let itemsFileName = "items.jsonl"
  public static let audioFolderName = "audio"

  public struct Result: Equatable, Sendable {
    public var folder: URL
    public var count: Int
    public var withAudio: Int
  }

  /// "JustSayIt-testset-2026-12-09-1530".
  public static func folderName(now: Date, timeZone: TimeZone = .current) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = timeZone
    f.dateFormat = "yyyy-MM-dd-HHmm"
    return "JustSayIt-testset-" + f.string(from: now)
  }

  /// "Exported 12 (10 with audio)".
  public static func summary(_ r: Result) -> String {
    "Exported \(r.count) (\(r.withAudio) with audio)"
  }

  /// The audio file name inside the test set (`<id>.m4a`).
  public static func audioFileName(for id: UUID) -> String { "\(id.uuidString).\(RecordingStore.fileExtension)" }

  /// One JSON line (no trailing newline). Every key is always there; a missing value is `null`.
  /// Keys: id, date (ISO 8601), mode, detectedLang, trueLang, text, correctText, note, audio, speechSeconds.
  public static func line(for item: TestSetItem, audio: String?) throws -> String {
    var o: [String: Any] = [
      "id": item.id.uuidString,
      "date": isoString(item.date),
      "mode": item.mode,
      "text": item.text,
      "speechSeconds": item.speechSeconds,
    ]
    o["detectedLang"] = item.detectedLang ?? NSNull()
    o["trueLang"] = item.trueLang ?? NSNull()
    o["correctText"] = item.correctText ?? NSNull()
    o["note"] = item.note ?? NSNull()
    o["audio"] = audio ?? NSNull()
    let data = try JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes])
    return String(decoding: data, as: UTF8.self)
  }

  /// Creates the folder inside `parent` (a numbered suffix when the name is taken), copies the audio that exists and
  /// writes `items.jsonl`, oldest row first. A recording that cannot be copied only leaves `audio` null for that row.
  /// Throws when the folder or the file cannot be written; then the half-made folder is removed.
  public static func export(_ items: [TestSetItem], into parent: URL, now: Date = Date(),
                            timeZone: TimeZone = .current) throws -> Result {
    let fm = FileManager.default
    let base = folderName(now: now, timeZone: timeZone)
    var folder = parent.appendingPathComponent(base, isDirectory: true)
    var n = 2
    while fm.fileExists(atPath: folder.path) {
      folder = parent.appendingPathComponent("\(base)-\(n)", isDirectory: true)
      n += 1
    }
    do {
      try fm.createDirectory(at: folder, withIntermediateDirectories: false)
      let audioDir = folder.appendingPathComponent(audioFolderName, isDirectory: true)
      var lines: [String] = []
      var withAudio = 0
      for item in items.sorted(by: { $0.date < $1.date }) {
        var audioName: String?
        if let src = item.audioURL, fm.fileExists(atPath: src.path) {
          let name = audioFileName(for: item.id)
          do {
            try fm.createDirectory(at: audioDir, withIntermediateDirectories: true)
            try fm.copyItem(at: src, to: audioDir.appendingPathComponent(name))
            audioName = "\(audioFolderName)/\(name)"
            withAudio += 1
          } catch {
            audioName = nil
          }
        }
        lines.append(try line(for: item, audio: audioName))
      }
      let body = lines.isEmpty ? "" : lines.joined(separator: "\n") + "\n"
      try Data(body.utf8).write(to: folder.appendingPathComponent(itemsFileName), options: .atomic)
      return Result(folder: folder, count: items.count, withAudio: withAudio)
    } catch {
      try? fm.removeItem(at: folder)
      throw error
    }
  }

  private static func isoString(_ d: Date) -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f.string(from: d)
  }
}
