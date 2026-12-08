import CSherpaOnnx
import Foundation

/// Wrappers around the sherpa-onnx C API: Silero VAD and SenseVoice. Not thread-safe: the actor calls them one at a time.

final class SileroVAD: @unchecked Sendable {
  static let sampleRate = 16000
  private let vad: OpaquePointer

  init(modelPath: String) throws {
    var config = SherpaOnnxVadModelConfig()
    let model = strdup(modelPath), provider = strdup("cpu")
    defer { free(model); free(provider) }
    config.silero_vad.model = UnsafePointer(model)
    config.silero_vad.threshold = 0.15  // far under the 0.5 default: soft, distant and synthetic voices score low, and a sentence must not lose its start (silence, noise, tones and clicks still give no segment)
    config.silero_vad.min_silence_duration = 0.4
    config.silero_vad.min_speech_duration = 0.2
    config.silero_vad.window_size = 512
    config.silero_vad.max_speech_duration = 30
    config.sample_rate = Int32(Self.sampleRate)
    config.num_threads = 1
    config.provider = UnsafePointer(provider)
    config.debug = 0
    guard let p = SherpaOnnxCreateVoiceActivityDetector(&config, 120) else { throw EngineError.loadFailed("VAD") }
    vad = p
  }

  deinit { SherpaOnnxDestroyVoiceActivityDetector(vad) }

  /// A gain that brings the loud frames of a quiet recording up to a normal speech level, for the VAD only (the
  /// recogniser gets the original samples). Silero gives a low speech probability to soft or distant voices, and
  /// then drops the start of a sentence. Recordings that are mostly very quiet noise are left alone (gain 1), and
  /// the gain is capped, so hiss does not turn into "speech".
  static func gain(for samples: [Float]) -> Float {
    let frame = 512
    guard samples.count >= frame else { return 1 }
    var levels: [Float] = []
    levels.reserveCapacity(samples.count / frame)
    var i = 0
    while i + frame <= samples.count {
      var sum: Float = 0
      for j in i..<(i + frame) { sum += samples[j] * samples[j] }
      levels.append((sum / Float(frame)).squareRoot())
      i += frame
    }
    levels.sort()
    let loud = levels[Int(Float(levels.count - 1) * 0.9)]
    if loud < 0.004 { return 1 }
    return min(8, max(1, 0.2 / loud))
  }

  /// Grows each segment outwards while there still is sound, so a sentence the VAD only half recognised (it is slow
  /// to notice soft or synthetic voices and then misses the start) is not cut. A segment stops growing at a quiet
  /// stretch of `maxQuiet` seconds, where quiet means below a few times the recording's noise floor.
  /// The VAD stays the gate: with no segment from it, nothing is added.
  static func extend(_ segments: [Range<Int>], in samples: [Float], maxQuiet: Double = 0.5) -> [Range<Int>] {
    let frame = 320  // 20 ms
    let n = samples.count / frame
    guard !segments.isEmpty, n > 4 else { return segments }
    var level = [Float](repeating: 0, count: n)
    for f in 0..<n {
      var sum: Float = 0
      for j in (f * frame)..<((f + 1) * frame) { sum += samples[j] * samples[j] }
      level[f] = (sum / Float(frame)).squareRoot()
    }
    let sorted = level.sorted()
    let floor = sorted[n / 5]
    let limit = max(floor * 4, 0.004)
    let maxRun = Int(maxQuiet * 50)
    func grow(from start: Int, step: Int) -> Int {  // frame index of the last sound frame found walking from `start`
      var f = start, last = start, quiet = 0
      while f >= 0, f < n {
        if level[f] >= limit { last = f; quiet = 0 } else { quiet += 1; if quiet >= maxRun { break } }
        f += step
      }
      return last
    }
    var out: [Range<Int>] = []
    for seg in segments {
      let a = grow(from: min(n - 1, seg.lowerBound / frame), step: -1) * frame
      let b = min(samples.count, (grow(from: min(n - 1, max(0, (seg.upperBound - 1) / frame)), step: 1) + 1) * frame)
      let r = min(seg.lowerBound, a)..<max(seg.upperBound, b)
      if let last = out.last, r.lowerBound <= last.upperBound {
        out[out.count - 1] = last.lowerBound..<max(last.upperBound, r.upperBound)
      } else { out.append(r) }
    }
    return out
  }

  /// Speech segments as [start, end) sample ranges.
  func segments(in input: [Float]) -> [Range<Int>] {
    let v = vad
    let g = Self.gain(for: input)
    let samples = g == 1 ? input : input.map { max(-1, min(1, $0 * g)) }
    SherpaOnnxVoiceActivityDetectorReset(v)
    var out: [Range<Int>] = []
    func drain() {
      while SherpaOnnxVoiceActivityDetectorEmpty(v) == 0 {
        if let seg = SherpaOnnxVoiceActivityDetectorFront(v) {
          let s = Int(seg.pointee.start), n = Int(seg.pointee.n)
          if n > 0 { out.append(s..<(s + n)) }
          SherpaOnnxDestroySpeechSegment(seg)
        }
        SherpaOnnxVoiceActivityDetectorPop(v)
      }
    }
    let chunk = 512
    samples.withUnsafeBufferPointer { buf in
      var i = 0
      while i < buf.count {
        let n = min(chunk, buf.count - i)
        SherpaOnnxVoiceActivityDetectorAcceptWaveform(v, buf.baseAddress! + i, Int32(n))
        drain()
        i += n
      }
    }
    SherpaOnnxVoiceActivityDetectorFlush(v)
    drain()
    return out
  }
}

final class SenseVoice: @unchecked Sendable {
  private let rec: OpaquePointer

  init(modelPath: String, tokensPath: String, threads: Int = 8) throws {
    var config = SherpaOnnxOfflineRecognizerConfig()
    let model = strdup(modelPath), tokens = strdup(tokensPath), provider = strdup("cpu")
    let lang = strdup(""), method = strdup("greedy_search")
    defer { free(model); free(tokens); free(provider); free(lang); free(method) }
    config.feat_config.sample_rate = 16000
    config.feat_config.feature_dim = 80
    config.model_config.sense_voice.model = UnsafePointer(model)
    config.model_config.sense_voice.language = UnsafePointer(lang)  // "" = auto
    config.model_config.sense_voice.use_itn = 1
    config.model_config.tokens = UnsafePointer(tokens)
    config.model_config.num_threads = Int32(threads)
    config.model_config.provider = UnsafePointer(provider)
    config.model_config.debug = 0
    config.decoding_method = UnsafePointer(method)
    guard let p = SherpaOnnxCreateOfflineRecognizer(&config) else { throw EngineError.loadFailed("SenseVoice") }
    rec = p
  }

  deinit { SherpaOnnxDestroyOfflineRecognizer(rec) }

  /// Returns the text and the language tag SenseVoice heard ("zh", "yue", "en", "ja", "ko", or "" if none).
  func run(_ samples: [Float]) -> (text: String, lang: String) {
    let r = rec
    guard let stream = SherpaOnnxCreateOfflineStream(r) else { return ("", "") }
    defer { SherpaOnnxDestroyOfflineStream(stream) }
    samples.withUnsafeBufferPointer { SherpaOnnxAcceptWaveformOffline(stream, 16000, $0.baseAddress, Int32($0.count)) }
    SherpaOnnxDecodeOfflineStream(r, stream)
    guard let res = SherpaOnnxGetOfflineStreamResult(stream) else { return ("", "") }
    defer { SherpaOnnxDestroyOfflineRecognizerResult(res) }
    let text = res.pointee.text.map { String(cString: $0) } ?? ""
    let lang = res.pointee.lang.map { String(cString: $0) } ?? ""
    return (text.trimmingCharacters(in: .whitespacesAndNewlines),
            lang.trimmingCharacters(in: CharacterSet(charactersIn: "<|> ")))
  }
}
