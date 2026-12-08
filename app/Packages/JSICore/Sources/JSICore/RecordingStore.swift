import AVFoundation
import Foundation

/// Saved dictation audio: `<folder>/<history id>.m4a`, AAC about 32 kbps, 16 kHz mono (about 14 MB per hour).
///
/// - Files are mode 0600 in a 0700 folder, and both are excluded from Time Machine / backups (the audio is the
///   user's own voice; retention must not be defeated by old backups).
/// - Written to a hidden temporary file first, then renamed, so a half-written clip never has a real name.
/// - Deletion is by history id: `delete`, `deleteAll`, and `sweep(keeping:)` (everything that no history row owns).
///   The `voice-check` sub-folder (clips of the optional voice check) is never touched by `sweep` or `deleteAll`.
/// - Nothing here knows about history or settings: the app decides when to call it.
public struct RecordingStore: Sendable {
  public static let fileExtension = "m4a"
  public static let bitRate = 32_000
  public static let sampleRate = 16_000
  public static let voiceCheckFolder = "voice-check"

  public let directory: URL

  public init(directory: URL = JSIPaths.supportDirectory.appendingPathComponent("recordings", isDirectory: true)) {
    self.directory = directory
  }

  public static var defaultStore: RecordingStore { RecordingStore() }

  public var voiceCheckDirectory: URL { directory.appendingPathComponent(Self.voiceCheckFolder, isDirectory: true) }

  public func url(for id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).\(Self.fileExtension)") }

  public func exists(_ id: UUID) -> Bool { Self.isRegularFile(url(for: id)) }

  /// The ids of the clips on disk (file names `<uuid>.m4a`).
  public func ids() -> Set<UUID> {
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
    return Set(names.compactMap(Self.id(fromFileName:)))
  }

  /// Total size of the saved clips in bytes (not the voice-check ones).
  public func totalBytes() -> Int {
    ids().reduce(0) { $0 + Self.size(of: url(for: $1)) }
  }

  // MARK: writing

  /// Encodes 16 kHz mono samples (-1...1) and stores them as `<id>.m4a`. Replaces an existing clip with that id.
  public func save(samples: [Float], id: UUID) throws {
    try write(samples: samples, to: url(for: id), in: directory)
  }

  /// A voice-check clip: `voice-check/<name>.m4a` (name made of letters, digits and "-"). Returns its URL.
  @discardableResult
  public func saveVoiceCheck(samples: [Float], name: String) throws -> URL {
    let safe = String(name.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "-" })
    let target = voiceCheckDirectory.appendingPathComponent("\(safe.isEmpty ? "clip" : safe).\(Self.fileExtension)")
    try write(samples: samples, to: target, in: voiceCheckDirectory)
    return target
  }

  private func write(samples: [Float], to target: URL, in folder: URL) throws {
    guard !samples.isEmpty else { throw RecordingError.noAudio }
    try Self.preparePrivateFolder(directory)
    if folder != directory { try Self.preparePrivateFolder(folder) }
    let tmp = folder.appendingPathComponent(".tmp-\(UInt64.random(in: .min ... .max)).\(Self.fileExtension)")
    do {
      try Self.encode(samples, to: tmp)
      guard chmod(tmp.path, 0o600) == 0 else { throw RecordingError.io(errno) }
      var u = tmp
      var v = URLResourceValues()
      v.isExcludedFromBackup = true
      try? u.setResourceValues(v)
      guard rename(tmp.path, target.path) == 0 else { throw RecordingError.io(errno) }
    } catch {
      unlink(tmp.path)
      throw error
    }
  }

  private static func encode(_ samples: [Float], to url: URL) throws {
    let settings: [String: Any] = [
      AVFormatIDKey: kAudioFormatMPEG4AAC,
      AVSampleRateKey: Double(sampleRate),
      AVNumberOfChannelsKey: 1,
      AVEncoderBitRateKey: bitRate,
    ]
    guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate), channels: 1, interleaved: false)
    else { throw RecordingError.badFormat }
    // Created (and tightened) before any audio is written; the folder is 0700 anyway.
    var file: AVAudioFile? = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    _ = chmod(url.path, 0o600)
    let chunk = sampleRate * 10
    var offset = 0
    while offset < samples.count {
      let n = min(chunk, samples.count - offset)
      guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)), let ch = buf.floatChannelData?[0]
      else { throw RecordingError.badFormat }
      buf.frameLength = AVAudioFrameCount(n)
      samples.withUnsafeBufferPointer { src in ch.update(from: src.baseAddress! + offset, count: n) }
      try file?.write(from: buf)
      offset += n
    }
    file = nil   // closing the file finalises the AAC stream
  }

  private static func preparePrivateFolder(_ url: URL) throws {
    try JSIPaths.ensurePrivateDirectory(url)
    var u = url
    var v = URLResourceValues()
    v.isExcludedFromBackup = true
    try? u.setResourceValues(v)
  }

  // MARK: deleting

  public func delete(_ id: UUID) {
    unlink(url(for: id).path)   // unlink: a symlink with that name is removed, never followed
  }

  /// Deletes every clip (not the voice-check ones). Returns how many.
  @discardableResult
  public func deleteAll() -> Int { sweep(keeping: []) }

  /// Deletes every clip whose id is not in `keeping`, and leftover temporary files. Returns how many clips went.
  @discardableResult
  public func sweep(keeping: Set<UUID>) -> Int {
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return 0 }
    var removed = 0
    for n in names {
      if n.hasPrefix(".tmp-") && n.hasSuffix(".\(Self.fileExtension)") {
        unlink(directory.appendingPathComponent(n).path)
      } else if let id = Self.id(fromFileName: n), !keeping.contains(id) {
        if unlink(directory.appendingPathComponent(n).path) == 0 { removed += 1 }
      }
    }
    return removed
  }

  /// Deletes clips last written before `cutoff` (by file date), whatever the history says. Returns how many.
  @discardableResult
  public func prune(olderThan cutoff: Date) -> Int {
    var removed = 0
    for id in ids() {
      let u = url(for: id)
      var st = stat()
      guard lstat(u.path, &st) == 0 else { continue }
      if Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)) < cutoff, unlink(u.path) == 0 { removed += 1 }
    }
    return removed
  }

  /// Deletes the voice-check clips. Returns how many.
  @discardableResult
  public func deleteVoiceCheck() -> Int {
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: voiceCheckDirectory.path) else { return 0 }
    var n = 0
    for name in names where unlink(voiceCheckDirectory.appendingPathComponent(name).path) == 0 { n += 1 }
    return n
  }

  // MARK: reading

  /// Audio file (m4a, wav, anything Core Audio reads) to 16 kHz mono Float32 samples.
  public static func samples(from url: URL, maxSeconds: Int = 6 * 60) throws -> [Float] {
    let file = try AVAudioFile(forReading: url)
    let inFormat = file.processingFormat
    let frames = AVAudioFrameCount(file.length)
    guard frames > 0 else { throw RecordingError.noAudio }
    guard Double(frames) <= Double(maxSeconds) * inFormat.sampleRate else { throw RecordingError.tooLong }
    guard let buf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: frames) else { throw RecordingError.badFormat }
    try file.read(into: buf)
    guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate), channels: 1, interleaved: false)
    else { throw RecordingError.badFormat }
    if inFormat.sampleRate == target.sampleRate, inFormat.channelCount == 1, let ch = buf.floatChannelData?[0] {
      return Array(UnsafeBufferPointer(start: ch, count: Int(buf.frameLength)))
    }
    guard let converter = AVAudioConverter(from: inFormat, to: target) else { throw RecordingError.badFormat }
    let cap = AVAudioFrameCount(Double(buf.frameLength) * target.sampleRate / inFormat.sampleRate) + 1024
    guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: cap) else { throw RecordingError.badFormat }
    var supplied = false
    var err: NSError?
    converter.convert(to: out, error: &err) { _, status in
      if supplied { status.pointee = .endOfStream; return nil }
      supplied = true
      status.pointee = .haveData
      return buf
    }
    if let err { throw err }
    guard let ch = out.floatChannelData?[0], out.frameLength > 0 else { throw RecordingError.noAudio }
    return Array(UnsafeBufferPointer(start: ch, count: Int(out.frameLength)))
  }

  // MARK: helpers

  static func id(fromFileName name: String) -> UUID? {
    let suffix = ".\(fileExtension)"
    guard name.hasSuffix(suffix) else { return nil }
    return UUID(uuidString: String(name.dropLast(suffix.count)))
  }

  private static func isRegularFile(_ url: URL) -> Bool {
    var st = stat()
    return lstat(url.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
  }

  private static func size(of url: URL) -> Int {
    var st = stat()
    return lstat(url.path, &st) == 0 ? Int(st.st_size) : 0
  }
}

public enum RecordingError: Error, Equatable, LocalizedError {
  case noAudio, tooLong, badFormat, io(Int32)

  public var errorDescription: String? {
    switch self {
    case .noAudio: return "no audio"
    case .tooLong: return "the recording is too long"
    case .badFormat: return "unsupported audio format"
    case .io(let e): return "file error \(e)"
    }
  }
}
