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
    config.silero_vad.threshold = 0.35  // a bit under the 0.5 default: dictation must not clip the start of a word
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

  /// Speech segments as [start, end) sample ranges.
  func segments(in samples: [Float]) -> [Range<Int>] {
    let v = vad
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

  init(modelPath: String, tokensPath: String, threads: Int = 4) throws {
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
