import AVFoundation

/// Records the default microphone as 16 kHz mono 16-bit PCM, in memory. Max 5 minutes.
final class Recorder {
  static let maxSeconds = 300
  private let engine = AVAudioEngine()
  private let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
  private let lock = NSLock()
  private var pcm = Data()
  private var limitHit = false
  private(set) var isRecording = false

  /// 0...1, called on the audio thread.
  var onLevel: (Float) -> Void = { _ in }
  /// Called (once, on the audio thread) when the 5-minute cap is reached.
  var onLimit: () -> Void = {}

  var seconds: Double {
    lock.lock(); defer { lock.unlock() }
    return Double(pcm.count) / 2.0 / 16000.0
  }

  func start() throws {
    guard !isRecording else { return }
    lock.lock(); pcm = Data(); limitHit = false; lock.unlock()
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

  /// Stops and returns the recording as a WAV file (header + PCM).
  func stop() -> Data {
    guard isRecording else { return Data() }
    engine.inputNode.removeTap(onBus: 0)
    engine.stop()
    isRecording = false
    lock.lock(); let data = pcm; pcm = Data(); lock.unlock()
    return Recorder.wav(fromPCM: data)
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
    guard error == nil, out.frameLength > 0, let ch = out.int16ChannelData?[0] else { return }
    let n = Int(out.frameLength)
    // Level meter: RMS mapped from about -50 dB...0 dB to 0...1.
    var sum: Float = 0
    for i in 0..<n { let s = Float(ch[i]) / 32768; sum += s * s }
    let rms = (sum / Float(n)).squareRoot()
    let db = 20 * log10(max(rms, 0.00001))
    onLevel(max(0, min(1, (db + 50) / 50)))

    lock.lock()
    let room = Recorder.maxSeconds * 16000 * 2 - pcm.count
    if room > 0 { pcm.append(UnsafeBufferPointer(start: UnsafeRawPointer(ch).assumingMemoryBound(to: UInt8.self), count: min(n * 2, room))) }
    let hit = room <= n * 2 && !limitHit
    if hit { limitHit = true }
    lock.unlock()
    if hit { onLimit() }
  }

  static func wav(fromPCM pcm: Data) -> Data {
    var h = Data()
    func u32(_ v: UInt32) { var x = v.littleEndian; h.append(Data(bytes: &x, count: 4)) }
    func u16(_ v: UInt16) { var x = v.littleEndian; h.append(Data(bytes: &x, count: 2)) }
    h.append("RIFF".data(using: .ascii)!); u32(UInt32(36 + pcm.count))
    h.append("WAVE".data(using: .ascii)!)
    h.append("fmt ".data(using: .ascii)!); u32(16); u16(1); u16(1); u32(16000); u32(32000); u16(2); u16(16)
    h.append("data".data(using: .ascii)!); u32(UInt32(pcm.count))
    return h + pcm
  }
}
