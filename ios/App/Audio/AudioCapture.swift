import AVFoundation
import Foundation

/// The microphone, as 16 kHz mono Float32 samples in memory (same format the Mac recorder hands the engine).
///
/// Two layers, so the keyboard session can keep the microphone open without recording everything:
///  - the *engine* (`startEngine` / `stopEngine`): the AVAudioSession is active and the input tap runs. While it runs the
///    app may stay alive in the background (UIBackgroundModes = audio), and iOS shows its orange microphone dot.
///  - a *capture* (`beginCapture` / `endCapture`): the stretch of audio that is kept. Outside a capture the samples are
///    dropped at once, never stored.
/// Nothing is written to disk.
final class AudioCapture: @unchecked Sendable {
  /// One dictation is at most 5 minutes (the Mac's limit).
  static let maxSeconds = 300

  private let engine = AVAudioEngine()
  private let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
  private let lock = NSLock()
  private var samples: [Float] = []
  private var capturing = false
  private var limitHit = false
  private var pendingLevels: [Float] = []
  private var lastLevel: Float = 0
  private(set) var engineRunning = false

  /// Called once (on the audio thread) when the 5-minute cap is reached during a capture.
  var onLimit: () -> Void = {}
  /// Called when the system stops us (a phone call, Siri, another app took the microphone).
  var onInterruption: () -> Void = {}

  private var observers: [NSObjectProtocol] = []

  var isCapturing: Bool { lock.lock(); defer { lock.unlock() }; return capturing }
  var captureSeconds: Double { lock.lock(); defer { lock.unlock() }; return Double(samples.count) / 16000 }
  var currentLevel: Float { lock.lock(); defer { lock.unlock() }; return lastLevel }

  /// The levels (0...1, one per 20 ms) measured since the last call.
  func drainLevels() -> [Float] {
    lock.lock(); defer { lock.unlock() }
    let out = pendingLevels
    pendingLevels.removeAll(keepingCapacity: true)
    return out
  }

  static func requestPermission() async -> Bool {
    await AVAudioApplication.requestRecordPermission()
  }
  static var permission: AVAudioApplication.recordPermission { AVAudioApplication.shared.recordPermission }

  func startEngine() throws {
    guard !engineRunning else { return }
    let session = AVAudioSession.sharedInstance()
    // playAndRecord so the audio session may run in the background; mixWithOthers so music keeps playing.
    try session.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .allowBluetoothHFP])
    try session.setActive(true)
    let input = engine.inputNode
    let inFormat = input.outputFormat(forBus: 0)
    guard inFormat.sampleRate > 0, let converter = AVAudioConverter(from: inFormat, to: outFormat) else {
      throw NSError(domain: "JustSayIt", code: 1, userInfo: [NSLocalizedDescriptionKey: "No microphone input"])
    }
    input.installTap(onBus: 0, bufferSize: 1024, format: inFormat) { [weak self] buffer, _ in
      self?.process(buffer, converter: converter, inRate: inFormat.sampleRate)
    }
    engine.prepare()
    do { try engine.start() } catch {
      input.removeTap(onBus: 0)
      try? session.setActive(false, options: .notifyOthersOnDeactivation)
      throw error
    }
    engineRunning = true
    let nc = NotificationCenter.default
    observers = [
      nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
        guard let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
        self?.onInterruption()
      },
      nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
        // A headset was plugged in or out: the tap format changed. Start over cleanly.
        self?.onInterruption()
      },
    ]
  }

  func stopEngine() {
    guard engineRunning else { return }
    for o in observers { NotificationCenter.default.removeObserver(o) }
    observers = []
    engine.inputNode.removeTap(onBus: 0)
    engine.stop()
    engineRunning = false
    lock.lock(); capturing = false; samples = []; pendingLevels = []; lastLevel = 0; lock.unlock()
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }

  func beginCapture() {
    lock.lock(); samples = []; samples.reserveCapacity(16000 * 30); limitHit = false; pendingLevels = []; capturing = true; lock.unlock()
  }

  /// The audio kept since `beginCapture` (empty when none).
  func endCapture() -> [Float] {
    lock.lock()
    capturing = false
    let data = samples
    samples = []; pendingLevels = []; lastLevel = 0
    lock.unlock()
    return data
  }

  private func process(_ buffer: AVAudioPCMBuffer, converter: AVAudioConverter, inRate: Double) {
    lock.lock(); let keep = capturing; lock.unlock()
    guard keep else { return }  // outside a capture the audio is dropped unread
    let capacity = AVAudioFrameCount(Double(buffer.frameLength) * 16000.0 / inRate) + 64
    guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return }
    var supplied = false
    var error: NSError?
    converter.convert(to: out, error: &error) { _, status in
      if supplied { status.pointee = .noDataNow; return nil }
      supplied = true
      status.pointee = .haveData
      return buffer
    }
    guard error == nil, out.frameLength > 0, let ch = out.floatChannelData?[0] else { return }
    let n = Int(out.frameLength)
    var levels: [Float] = []
    var offset = 0
    while offset < n {
      let c = min(LevelMeter.chunk, n - offset)
      let m = LevelMeter.measure(ch + offset, count: c)
      levels.append(LevelMeter.level(rms: m.rms, peak: m.peak))
      offset += c
    }
    lock.lock()
    pendingLevels.append(contentsOf: levels)
    if pendingLevels.count > 100 { pendingLevels.removeFirst(pendingLevels.count - 100) }
    lastLevel = levels.last ?? 0
    let room = Self.maxSeconds * 16000 - samples.count
    if room > 0 { samples.append(contentsOf: UnsafeBufferPointer(start: ch, count: min(n, room))) }
    let hit = room <= n && !limitHit
    if hit { limitHit = true }
    lock.unlock()
    if hit { onLimit() }
  }
}

/// The numbers behind the level meter (the Mac app's LevelMeter, unchanged): decibels between a floor and a ceiling,
/// silence is exactly 0.
enum LevelMeter {
  static let floorDB: Float = -50
  static let ceilDB: Float = -14
  /// 20 ms of 16 kHz audio.
  static let chunk = 320

  static func measure(_ samples: UnsafePointer<Float>, count: Int) -> (rms: Float, peak: Float) {
    guard count > 0 else { return (0, 0) }
    var sum: Float = 0, peak: Float = 0
    for i in 0..<count { let s = samples[i]; sum += s * s; peak = max(peak, abs(s)) }
    return ((sum / Float(count)).squareRoot(), peak)
  }

  static func level(rms: Float, peak: Float) -> Float { min(1, norm(rms) * 0.85 + norm(peak) * 0.15) }

  static func norm(_ amplitude: Float) -> Float {
    guard amplitude > 0.000_01 else { return 0 }
    let db = 20 * log10(amplitude)
    guard db > floorDB else { return 0 }
    return min(1, (db - floorDB) / (ceilDB - floorDB))
  }
}
