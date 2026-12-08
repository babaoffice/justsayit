import Foundation

/// The numbers behind the overlay's level meter. Pure Swift (no AppKit, no audio), so `--selftest-ui` can check them.
///
/// The recorder measures every 20 ms of the real microphone signal (`measure`), turns it into one 0...1 level
/// (`level`), and the overlay smooths it (`LevelSmoother`) and keeps a short scrolling history (`LevelTrace`).
/// Nothing here invents movement: silence gives exactly 0, so the bars stay a flat line.
enum LevelMeter {
  /// Signals below `floorDB` count as silence (room noise); `ceilDB` is "very loud speech" (bars at full height).
  static let floorDB: Float = -50
  static let ceilDB: Float = -14
  /// 20 ms of 16 kHz audio: the unit the recorder measures.
  static let chunk = 320

  /// RMS and peak (both 0...1) of `count` samples.
  static func measure(_ samples: UnsafePointer<Float>, count: Int) -> (rms: Float, peak: Float) {
    guard count > 0 else { return (0, 0) }
    var sum: Float = 0
    var peak: Float = 0
    for i in 0..<count {
      let s = samples[i]
      sum += s * s
      peak = max(peak, abs(s))
    }
    return ((sum / Float(count)).squareRoot(), peak)
  }

  /// One 0...1 level: RMS carries it, the peak adds the quick consonant "tick".
  static func level(rms: Float, peak: Float) -> Float {
    min(1, norm(rms) * 0.85 + norm(peak) * 0.15)
  }

  /// Amplitude (0...1) to 0...1 on a decibel scale between the floor and the ceiling. Below the floor = 0.
  static func norm(_ amplitude: Float) -> Float {
    guard amplitude > 0.000_01 else { return 0 }
    let db = 20 * log10(amplitude)
    guard db > floorDB else { return 0 }
    return min(1, (db - floorDB) / (ceilDB - floorDB))
  }
}

/// Fast attack, slower decay, so the bars jump up with the voice and fall back smoothly.
struct LevelSmoother {
  var value: Float = 0
  var attack: Float = 0.65
  var decay: Float = 0.2

  mutating func step(_ target: Float) -> Float {
    let k = target > value ? attack : decay
    value += (target - value) * k
    if value < 0.003 && target == 0 { value = 0 }   // settle exactly on the idle line
    return value
  }
}

/// The scrolling bars: `count - 1` finished bars plus the live one on the right. A new bar is finished every
/// `ticksPerBar` ticks (30 ticks a second, 2 ticks a bar: 24 bars show about 1.5 s) and keeps the loudest value seen in
/// those ticks, so a short syllable is never lost.
struct LevelTrace {
  private(set) var finished: [Float]
  private(set) var live: Float = 0
  private var sinceFinish: Float = 0
  private var ticks = 0
  let ticksPerBar = 2

  init(count: Int = 24) { finished = [Float](repeating: 0, count: max(2, count) - 1) }

  var bars: [Float] { finished + [live] }

  mutating func push(_ level: Float) {
    live = level
    sinceFinish = max(sinceFinish, level)
    ticks += 1
    if ticks >= ticksPerBar {
      finished.removeFirst()
      finished.append(sinceFinish)
      sinceFinish = 0
      ticks = 0
    }
  }

  mutating func reset() {
    self = LevelTrace(count: finished.count + 1)
  }
}
