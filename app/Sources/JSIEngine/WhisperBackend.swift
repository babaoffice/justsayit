import Foundation
import whisper

/// whisper.cpp (Metal): language detection and transcription of every language SenseVoice does not handle.
/// Only this file imports `whisper`, and only LlamaBackend.swift imports `llama`: each framework carries its own ggml.
final class WhisperBackend: @unchecked Sendable {
  private let ctx: OpaquePointer
  private let threads: Int32 = 4

  init(modelPath: String) throws {
    // Silence whisper's and ggml's logging; only a debug build with JUSTSAYIT_DEBUG=1 may show it (it can echo text).
    #if DEBUG
    if ProcessInfo.processInfo.environment["JUSTSAYIT_DEBUG"] != "1" { whisper_log_set({ _, _, _ in }, nil) }
    #else
    whisper_log_set({ _, _, _ in }, nil)
    #endif
    var cp = whisper_context_default_params()
    cp.use_gpu = true
    cp.flash_attn = true
    guard let c = whisper_init_from_file_with_params(modelPath, cp) else { throw EngineError.loadFailed("Whisper") }
    ctx = c
  }

  deinit { release() }

  private var released = false
  /// Frees the context (and its Metal buffers). Safe to call twice; the backend cannot be used afterwards.
  func release() {
    guard !released else { return }
    released = true
    whisper_free(ctx)
  }

  /// Language probabilities from the first seconds of audio, keyed by code ("en", "yue", ...).
  ///
  /// The encoder is the expensive part (about 300 ms for a full 30 s window), and a language is clear from the first
  /// few seconds, so detection uses a shortened audio context (6-10 s) and costs about 100 ms. whisper.cpp only
  /// offers the context as a `whisper_full` parameter, so a first `whisper_full` call computes the mel spectrogram
  /// and sets the context, then stops at once (its encoder-begin callback says no); `whisper_lang_auto_detect` then
  /// encodes with that short context and returns the probabilities. `transcribe` sets the full window again.
  func detectLanguage(_ samples: [Float]) -> [String: Float] {
    let n = min(samples.count, 9 * 16000)
    let ac = Int32(min(1500, max(300, n / 16000 * 50 + 50)))
    var p = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
    p.n_threads = threads
    p.print_special = false; p.print_progress = false; p.print_realtime = false; p.print_timestamps = false
    p.audio_ctx = ac
    p.encoder_begin_callback = { _, _, _ in false }
    _ = "en".withCString { l -> Int32 in
      p.language = l
      return samples.withUnsafeBufferPointer { whisper_full(ctx, p, $0.baseAddress, Int32(n)) }
    }
    var probs = [Float](repeating: 0, count: Int(whisper_lang_max_id()) + 1)
    let top = probs.withUnsafeMutableBufferPointer { whisper_lang_auto_detect(ctx, 0, threads, $0.baseAddress) }
    guard top >= 0 else { return [:] }
    var out: [String: Float] = [:]
    for (i, pr) in probs.enumerated() {
      if let s = whisper_lang_str(Int32(i)) { out[String(cString: s)] = pr }
    }
    return out
  }

  /// What Whisper wrote, with how sure it was: the mean log-probability of the text tokens (0 = certain, below -1 = shaky).
  struct Scored { var text: String; var avgLogProb: Double }

  func transcribe(_ samples: [Float], lang: String, prompt: String) -> String {
    transcribeScored(samples, lang: lang, prompt: prompt).text
  }

  func transcribeScored(_ samples: [Float], lang: String, prompt: String) -> Scored {
    var p = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
    p.n_threads = threads
    p.translate = false
    p.no_context = true
    p.no_timestamps = true
    p.single_segment = false
    p.print_special = false
    p.print_progress = false
    p.print_realtime = false
    p.print_timestamps = false
    p.temperature = 0
    p.temperature_inc = 0  // no fallback re-decodes: deterministic and fast
    p.suppress_nst = true
    p.detect_language = false
    p.audio_ctx = 0  // full 30 s window: reduced context costs accuracy (and resets what detectLanguage set)
    return lang.withCString { l in
      prompt.withCString { pr in
        p.language = l
        p.initial_prompt = prompt.isEmpty ? nil : pr
        let rc = samples.withUnsafeBufferPointer { whisper_full(ctx, p, $0.baseAddress, Int32($0.count)) }
        guard rc == 0 else { return Scored(text: "", avgLogProb: -10) }
        var text = ""
        var sum = 0.0, n = 0
        let eot = whisper_token_eot(ctx)
        for i in 0..<whisper_full_n_segments(ctx) {
          if let s = whisper_full_get_segment_text(ctx, i) { text += String(cString: s) }
          for t in 0..<whisper_full_n_tokens(ctx, i) where whisper_full_get_token_id(ctx, i, t) < eot {
            sum += log(Double(max(1e-6, whisper_full_get_token_p(ctx, i, t)))); n += 1
          }
        }
        return Scored(text: text.trimmingCharacters(in: .whitespacesAndNewlines), avgLogProb: n > 0 ? sum / Double(n) : -10)
      }
    }
  }
}
