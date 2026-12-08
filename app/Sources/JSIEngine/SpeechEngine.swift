import Foundation
import JSICore

/// How the transcript is cleaned. `raw` skips the cleanup model.
public enum Mode: String, Sendable, CaseIterable {
  case spoken, written, raw
}

public struct TranscriptionResult: Sendable, Equatable {
  /// The recognised text before cleanup (Traditional characters for Chinese).
  public var raw: String
  /// What to paste: the cleaned text, or `raw` when cleanup was skipped or rejected.
  public var text: String
  /// Language code the transcript was made as ("yue", "zh", "en", ...). Empty when there was no speech.
  public var lang: String
  public var asrMs: Int
  public var llmMs: Int
  public var cleaned: Bool
  /// Seconds of speech the VAD found.
  public var speechSeconds: Double
}

public enum EngineError: Error, LocalizedError, Sendable {
  case loadFailed(String)
  case notReady(String)
  case badAudio(String)

  public var errorDescription: String? {
    switch self {
    case .loadFailed(let w): return "Could not load the \(w) model"
    case .notReady(let w): return w
    case .badAudio(let w): return "Bad audio: \(w)"
    }
  }
}

/// What has loaded so far. Dictation needs `speech`; `whisper` adds the other 97 languages; `llm` adds cleanup.
public struct EngineReadiness: Sendable, Equatable {
  public var speech = false   // Silero VAD + SenseVoice
  public var whisper = false
  public var llm = false
  public var finished = false // the background loading is over (successfully or not)
  public var errors: [String] = []
}

/// Speech recognition and cleanup, all in this process: Silero VAD + SenseVoice (sherpa-onnx), Whisper (whisper.cpp)
/// and the cleanup model (llama.cpp). One request at a time; models load lazily in the background after `start()`.
public actor SpeechEngine {
  public struct Files: Sendable {
    public var vad: URL, senseVoice: URL, tokens: URL, whisper: URL, llm: URL
    /// The default layout of `~/Library/Application Support/JustSayIt/models` (same as the model manifest).
    public init(models: URL = JSIPaths.modelsDirectory) {
      vad = models.appendingPathComponent("vad/silero_vad_v5.onnx")
      let sv = "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17"
      senseVoice = models.appendingPathComponent("\(sv)/model.int8.onnx")
      tokens = models.appendingPathComponent("\(sv)/tokens.txt")
      whisper = models.appendingPathComponent("whisper/ggml-large-v3-turbo-q5_0.bin")
      llm = models.appendingPathComponent("llm/Qwen3-4B-Instruct-2507-Q4_K_M.gguf")
    }
  }

  private let files: Files
  private let timing = ProcessInfo.processInfo.environment["JUSTSAYIT_TIMING"] == "1"
  private let debug = ProcessInfo.processInfo.environment["JUSTSAYIT_DEBUG"] == "1"
  private var vad: SileroVAD?
  private var senseVoice: SenseVoice?
  private var whisper: WhisperBackend?
  private var llm: LlamaBackend?
  private var loader: Task<Void, Never>?
  public private(set) var readiness = EngineReadiness()

  public init(files: Files = Files()) { self.files = files }

  // MARK: loading

  /// Starts loading in the background (VAD + SenseVoice, then Whisper, then the cleanup model). Safe to call twice.
  /// Loading runs off the actor, so a dictation can run while the later models are still loading.
  public func start(skipCleanupModel: Bool = false) {
    guard loader == nil else { return }
    let files = self.files
    loader = Task.detached(priority: .userInitiated) { [weak self] in
      func missing(_ u: URL) -> Bool { !FileManager.default.fileExists(atPath: u.path) }
      // 1. VAD + SenseVoice
      if missing(files.vad) || missing(files.senseVoice) || missing(files.tokens) {
        await self?.fail("speech model files are missing")
      } else {
        do {
          let v = try SileroVAD(modelPath: files.vad.path)
          let s = try SenseVoice(modelPath: files.senseVoice.path, tokensPath: files.tokens.path)
          await self?.set(vad: v, senseVoice: s)
        } catch { await self?.fail("\(error.localizedDescription)") }
      }
      // 2. Whisper
      if missing(files.whisper) {
        await self?.fail("Whisper model file is missing")
      } else {
        do { await self?.set(whisper: try WhisperBackend(modelPath: files.whisper.path)) }
        catch { await self?.fail("\(error.localizedDescription)") }
      }
      // 3. Cleanup model, with one tiny warm-up generation before it is handed over
      if skipCleanupModel || ProcessInfo.processInfo.environment["JUSTSAYIT_NO_LLM"] == "1" {
        // cleanup stays off
      } else if missing(files.llm) {
        await self?.fail("cleanup model file is missing")
      } else {
        do {
          let l = try LlamaBackend(modelPath: files.llm.path)
          // one tiny generation with the real spoken prompt: compiles the GPU kernels and fills the prompt cache
          let vocab = (try? Vocabulary.load()) ?? Vocabulary.parse(Vocabulary.defaultText)
          if let p = try? buildCleanupPrompt(mode: .spoken, lang: "yue", vocab: vocab, text: "你好，測試一下。") {
            _ = l.chat(system: p.system, user: p.user, maxTokens: 16)
          }
          await self?.set(llm: l)
        } catch { await self?.fail("\(error.localizedDescription)") }
      }
      await self?.finishLoading()
    }
  }

  private func set(vad: SileroVAD, senseVoice: SenseVoice) { self.vad = vad; self.senseVoice = senseVoice; readiness.speech = true }
  private func set(whisper: WhisperBackend) { self.whisper = whisper; readiness.whisper = true }
  private func set(llm: LlamaBackend) { self.llm = llm; readiness.llm = true }
  private func fail(_ message: String) { readiness.errors.append(message) }
  private func finishLoading() { readiness.finished = true }

  /// Waits (polling) until speech is ready, and also the cleanup model when `cleanup` is true, or loading is over.
  public func waitUntilReady(cleanup: Bool, timeout: TimeInterval = 120) async throws {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
      let r = readiness
      if r.speech && r.whisper && (!cleanup || r.llm) { return }
      if r.finished { return }
      try await Task.sleep(nanoseconds: 50_000_000)
    }
    throw EngineError.notReady("Models are still loading")
  }

  // MARK: transcribing

  /// 16 kHz mono Float32 samples in, text out. Runs the whole pipeline: VAD, language, ASR, cleanup.
  public func transcribe(_ samples: [Float], mode: Mode) async throws -> TranscriptionResult {
    guard let vad, let senseVoice else {
      throw EngineError.notReady(readiness.errors.last ?? "Loading models")
    }
    let t0 = DispatchTime.now()
    func ms(since t: DispatchTime) -> Int { Int((DispatchTime.now().uptimeNanoseconds - t.uptimeNanoseconds) / 1_000_000) }
    func empty() -> TranscriptionResult {
      TranscriptionResult(raw: "", text: "", lang: "", asrMs: ms(since: t0), llmMs: 0, cleaned: false, speechSeconds: 0)
    }

    // 1. VAD: keep the speech, with 0.2 s of padding either side of each piece
    let segs = vad.segments(in: samples)
    let tVad = ms(since: t0)
    if timing { log("vad segments: \(segs.map { String(format: "%.2f-%.2f", Double($0.lowerBound) / 16000, Double($0.upperBound) / 16000) })") }
    if segs.isEmpty { return empty() }
    let speechSeconds = Double(segs.reduce(0) { $0 + $1.count }) / 16000
    let pad = 3200
    var merged: [Range<Int>] = []
    for s in segs {
      let r = max(0, s.lowerBound - pad)..<min(samples.count, s.upperBound + pad)
      if let last = merged.last, r.lowerBound <= last.upperBound {
        merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, r.upperBound)
      } else { merged.append(r) }
    }
    var speech: [Float] = []
    speech.reserveCapacity(merged.reduce(0) { $0 + $1.count })
    for r in merged { speech.append(contentsOf: samples[r]) }

    // 2 + 3. language, then SenseVoice (Chinese / Cantonese) or Whisper (everything else)
    var lang: String
    var text: String
    var tLang = 0
    if let whisper {
      // Language detection costs ~60 ms (short audio context, see WhisperBackend). Running SenseVoice beside it
      // "just in case" was tried: it saves ~70 ms for Chinese but slows Whisper's decode by 70-130 ms for the rest.
      lang = chooseLanguage(probs: whisper.detectLanguage(speech))
      tLang = ms(since: t0)
      if usesSenseVoice(lang) {
        text = senseVoice.run(speech).text
      } else {
        let vocab = (try? Vocabulary.load()) ?? Vocabulary.parse(Vocabulary.defaultText)
        text = whisper.transcribe(speech, lang: lang, prompt: vocab.joined(separator: ", "))
        text = Self.dropNonSpeechTags(text)
        if isLikelyHallucination(text: text, speechSeconds: speechSeconds) { text = "" }
      }
    } else {  // Whisper not loaded yet: SenseVoice alone, with the language it reports
      let r = senseVoice.run(speech)
      text = r.text
      lang = ["zh", "yue", "en", "ja", "ko"].contains(r.lang) ? r.lang : "zh"
    }
    if isChinese(lang) { text = toTraditional(text) }
    let raw = sanitize(text)
    let asrMs = ms(since: t0)
    if timing { log("timing: vad \(tVad) ms, +lang \(tLang - tVad) ms, +asr \(asrMs - max(tLang, tVad)) ms") }
    if raw.isEmpty {
      return TranscriptionResult(raw: "", text: "", lang: lang, asrMs: asrMs, llmMs: 0, cleaned: false, speechSeconds: speechSeconds)
    }

    // 4. cleanup
    var out = raw, cleaned = false, llmMs = 0
    if mode != .raw, raw.unicodeScalars.count >= 6, let llm {
      let t1 = DispatchTime.now()
      do {
        let vocab = (try? Vocabulary.load()) ?? Vocabulary.parse(Vocabulary.defaultText)
        let p = try buildCleanupPrompt(mode: mode == .written ? .written : .spoken, lang: lang, vocab: vocab, text: raw)
        if let gen = llm.chat(system: p.system, user: p.user, maxTokens: max(64, raw.unicodeScalars.count * 3)) {
          let candidate = sanitize(stripModelOutput(gen))
          if looksSafe(raw: raw, cleaned: candidate, lang: lang) {
            out = sanitize(isChinese(lang) ? toTraditional(candidate) : candidate)
            cleaned = true
          } else {
            log("cleanup rejected, using raw" + (debug ? ": \(candidate)" : ""))
          }
        }
      } catch { log("cleanup error: \(debug ? "\(error)" : "prompt")") }
      llmMs = ms(since: t1)
    }
    log("[\(lang)] asr \(asrMs)ms llm \(llmMs)ms | \(raw.unicodeScalars.count) -> \(out.unicodeScalars.count) chars\(cleaned ? " cleaned" : "")")
    if debug { log("  raw=\(raw) text=\(out)") }
    return TranscriptionResult(raw: raw, text: out, lang: lang, asrMs: asrMs, llmMs: llmMs, cleaned: cleaned, speechSeconds: speechSeconds)
  }

  /// Whisper writes "[BLANK_AUDIO]", "(music)" and similar for non-speech; a transcript that is only that is empty.
  nonisolated static func dropNonSpeechTags(_ t: String) -> String {
    let s = t.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.range(of: #"^[\[\(\*♪][^\]\)]*[\]\)\*♪]?$"#, options: .regularExpression) != nil { return "" }
    return s
  }

  private nonisolated func log(_ s: String) {
    FileHandle.standardError.write(Data((s + "\n").utf8))
  }
}

// MARK: - WAV

public enum WAV {
  /// 16-bit PCM WAV bytes to 16 kHz mono Float32 (mixes channels down and resamples linearly, like the Python engine).
  public static func samples(from data: Data, maxSeconds: Int = 6 * 60) throws -> [Float] {
    func u16(_ o: Int) -> Int { Int(data[o]) | Int(data[o + 1]) << 8 }
    func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
    guard data.count > 44, data.prefix(4) == Data("RIFF".utf8), data[8..<12] == Data("WAVE".utf8) else {
      throw EngineError.badAudio("not a WAV file")
    }
    var pos = 12, rate = 0, ch = 0, bits = 0, fmtTag = 0
    var pcm: Range<Int>?
    while pos + 8 <= data.count {
      let id = String(decoding: data[pos..<pos + 4], as: UTF8.self)
      var size = u32(pos + 4)
      let body = pos + 8
      if body + size > data.count { size = data.count - body }
      if id == "fmt " && size >= 16 {
        fmtTag = u16(body); ch = u16(body + 2); rate = u32(body + 4); bits = u16(body + 14)
      } else if id == "data" { pcm = body..<(body + size); break }
      pos = body + size + (size & 1)
    }
    guard let pcm, (fmtTag == 1 || fmtTag == 0xFFFE), bits == 16 else { throw EngineError.badAudio("expected 16-bit PCM") }
    guard (8000...96000).contains(rate), (1...8).contains(ch) else { throw EngineError.badAudio("unsupported format") }
    let frames = pcm.count / (2 * ch)
    guard frames > 0 else { throw EngineError.badAudio("no audio") }
    guard frames <= maxSeconds * rate else { throw EngineError.badAudio("audio is too long") }
    var mono = [Float](repeating: 0, count: frames)
    data.withUnsafeBytes { raw in
      let p = raw.baseAddress!.advanced(by: pcm.lowerBound).assumingMemoryBound(to: Int16.self)
      for i in 0..<frames {
        var acc: Float = 0
        for c in 0..<ch { acc += Float(Int16(littleEndian: p[i * ch + c])) }
        mono[i] = acc / Float(ch) / 32768
      }
    }
    if rate == 16000 { return mono }
    let n = frames * 16000 / rate
    var out = [Float](repeating: 0, count: n)
    let step = Double(frames - 1) / Double(max(1, n - 1))
    for i in 0..<n {
      let x = Double(i) * step, j = Int(x), f = Float(x - Double(j))
      out[i] = mono[j] * (1 - f) + mono[min(j + 1, frames - 1)] * f
    }
    return out
  }
}
