import AVFoundation

/// The start / stop cue for dictation: a short rising "ding" when recording starts, the same sound played backwards when it
/// stops. Made in code (no sound file), kept in memory, played with AVAudioPlayer. Settings → Dictation key → "Start and
/// stop sounds" turns it off (`HotkeySettings.keySounds`).
@MainActor
final class KeySounds {
  static let shared = KeySounds()

  static let sampleRate = 44_100.0
  /// How long the cue lasts. The start cue plays while the microphone already records, so `App` blanks this much of the
  /// start of the audio (`leadSamples16k`) to keep the ding out of what is heard.
  static let duration = 0.15
  static var leadSamples16k: Int { Int((duration + 0.1) * 16_000) }
  static let volume: Float = 0.35

  private lazy var startPlayer: AVAudioPlayer? = Self.player(Self.startSamples)
  private lazy var stopPlayer: AVAudioPlayer? = Self.player(Self.startSamples.reversed())

  /// Loads both players ahead, so the first press has no delay.
  func prepare() { _ = startPlayer; _ = stopPlayer }

  func playStart() { stopPlayer?.stop(); restart(startPlayer) }
  func playStop() { startPlayer?.stop(); restart(stopPlayer) }
  /// A press that turned out to be a shortcut (⌥ + another key): cut the start cue, play nothing.
  func cancel() { startPlayer?.stop() }

  private func restart(_ p: AVAudioPlayer?) {
    guard let p else { return }
    p.currentTime = 0
    p.play()
  }

  private static func player(_ samples: [Float]) -> AVAudioPlayer? {
    guard let p = try? AVAudioPlayer(data: wav(samples)) else { return nil }
    p.volume = volume
    p.prepareToPlay()
    return p
  }

  /// A soft two-partial tone gliding 660 → 990 Hz in the first 40 ms, quick attack, fast decay, faded to zero at the end.
  static let startSamples: [Float] = {
    let n = Int(duration * sampleRate)
    var out = [Float](repeating: 0, count: n)
    var phase = 0.0
    for i in 0..<n {
      let t = Double(i) / sampleRate
      let glide = min(t / 0.04, 1)
      let f = 660 + (990 - 660) * (1 - pow(1 - glide, 2))
      phase += 2 * Double.pi * f / sampleRate
      let attack = min(t / 0.004, 1)
      let decay = exp(-t / 0.045)
      let tail = min(Double(n - i) / (0.01 * sampleRate), 1)
      let v = (sin(phase) + 0.25 * sin(2 * phase)) / 1.25
      out[i] = Float(v * attack * decay * tail * 0.8)
    }
    return out
  }()

  /// 16-bit mono PCM WAV of `samples` (−1…1).
  static func wav(_ samples: [Float]) -> Data {
    var d = Data()
    func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    let rate = UInt32(sampleRate), bytes = UInt32(samples.count * 2)
    d.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes); d.append(contentsOf: Array("WAVE".utf8))
    d.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
    d.append(contentsOf: Array("data".utf8)); u32(bytes)
    for s in samples { u16(UInt16(bitPattern: Int16(max(-1, min(1, s)) * 32_767))) }
    return d
  }
}
