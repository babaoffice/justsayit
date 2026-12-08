import AVFoundation

/// Records the default microphone as 16 kHz mono Float32 samples, in memory. Max 5 minutes.
/// The samples go straight to `SpeechEngine.transcribe`; nothing is written to disk.
final class Recorder {
  static let maxSeconds = 300
  private let engine = AVAudioEngine()
  private let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
  private let lock = NSLock()
  private var samples: [Float] = []
  private var limitHit = false
  private(set) var isRecording = false

  /// 0...1, called on the audio thread.
  var onLevel: (Float) -> Void = { _ in }
  /// Called (once, on the audio thread) when the 5-minute cap is reached.
  var onLimit: () -> Void = {}

  var seconds: Double {
    lock.lock(); defer { lock.unlock() }
    return Double(samples.count) / 16000.0
  }

  func start() throws {
    guard !isRecording else { return }
    lock.lock(); samples = []; samples.reserveCapacity(16000 * 30); limitHit = false; lock.unlock()
    let input = engine.inputNode
    let inFormat = input.outputFormat(forBus: 0)
    guard inFormat.sampleRate > 0, let converter = AVAudioConverter(from: inFormat, to: outFormat) else {
      throw NSError(domain: "JustSayIt", code: 1, userInfo: [NSLocalizedDescriptionKey: "No microphone input"])
    }
    input.installTap(onBus: 0, bufferSize: 4096, format: inFormat) { [weak self] buffer, _ in
      self?.process(buffer, converter: converter, inRate: inFormat.sampleRate)
    }
    engine.prepare()
    do { try engine.start() } catch {
      input.removeTap(onBus: 0)
      throw error
    }
    isRecording = true
  }

  /// Stops and returns the recording as 16 kHz mono samples (-1...1).
  func stop() -> [Float] {
    guard isRecording else { return [] }
    engine.inputNode.removeTap(onBus: 0)
    engine.stop()
    isRecording = false
    lock.lock(); let data = samples; samples = []; lock.unlock()
    return data
  }

  func cancel() { _ = stop() }

  private func process(_ buffer: AVAudioPCMBuffer, converter: AVAudioConverter, inRate: Double) {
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
    // Level meter: RMS mapped from about -50 dB...0 dB to 0...1.
    var sum: Float = 0
    for i in 0..<n { let s = ch[i]; sum += s * s }
    let rms = (sum / Float(n)).squareRoot()
    let db = 20 * log10(max(rms, 0.00001))
    onLevel(max(0, min(1, (db + 50) / 50)))

    lock.lock()
    let room = Recorder.maxSeconds * 16000 - samples.count
    if room > 0 { samples.append(contentsOf: UnsafeBufferPointer(start: ch, count: min(n, room))) }
    let hit = room <= n && !limitHit
    if hit { limitHit = true }
    lock.unlock()
    if hit { onLimit() }
  }
}
