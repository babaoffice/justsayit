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
  /// Routing details for experiments (`--compare --cfg=dump=1`): language probabilities, Whisper confidence, which step ran.
  public var notes: String = ""
  /// A short line for the user when a cloud step failed and this Mac did the work instead ("Cloud failed: timed out. Used this Mac."). Empty otherwise.
  public var cloudNote: String = ""
  /// True when the transcript came from the cloud speech API / the cleanup came from a cloud model.
  public var usedCloudSpeech = false
  public var usedCloudCleanup = false
}

/// How one dictation is run. The defaults are what the app does; `--compare --cfg=` changes them to try an idea.
public struct EngineOptions: Sendable, Equatable {
  public enum ChineseASR: String, Sendable { case senseVoice, whisper }
  /// Which recogniser writes Chinese and Cantonese (and Chinese mixed with English).
  public var chineseASR: ChineseASR = .senseVoice
  /// With Whisper for Chinese: the language it is forced to ("yue" or "zh"); nil = the language routing chose.
  public var whisperChineseLanguage: String?
  /// With Whisper: how many vocabulary words go into its initial prompt, and whether a short Cantonese hint comes first.
  public var whisperVocabLimit = 40
  public var whisperHint = false
  /// If SenseVoice's text is mostly Latin letters, or Chinese is under 0.6 of Whisper's language probability and
  /// English is one of the speaker's languages, also run Whisper in English and keep it when it is clearly better.
  public var latinReroute = false
  /// Chinese path: also run Whisper (beside SenseVoice, in parallel) and give the cleanup model both transcripts, so it
  /// keeps SenseVoice's Cantonese and takes English names and terms from Whisper.
  public var fusion = true
  /// Cantonese orthography (系 → 係, 噶 → 㗎), spoken letters ("a d r" → "ADR"), numerals to digits.
  public var orthography = true
  public var itn = true
  /// Written mode: reject a rewrite that dropped or added content, and fall back to the spoken cleanup.
  public var writtenGuard = false
  /// The words for this run instead of `vocab.txt` (experiments; also keeps `--compare` from reading the saved file).
  public var vocabulary: [String]?
  /// Adds routing details to `TranscriptionResult.notes`.
  public var dump = false
  public init() {}
  public static let `default` = EngineOptions()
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
    /// The folder the files live in (where `.verified.json` is); each file is checked against it right before loading.
    public var modelsDirectory: URL
    /// The default layout of `~/Library/Application Support/JustSayIt/models` (same as the model manifest).
    public init(models: URL = JSIPaths.modelsDirectory) {
      modelsDirectory = models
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
  #if DEBUG
  /// Debug builds only: JUSTSAYIT_DEBUG=1 prints transcripts. Release builds have no such switch.
  private let debug = ProcessInfo.processInfo.environment["JUSTSAYIT_DEBUG"] == "1"
  #endif
  private var vad: SileroVAD?
  private var senseVoice: SenseVoice?
  private var whisper: WhisperBackend?
  private var llm: LlamaBackend?
  private var loader: Task<Void, Never>?
  public private(set) var readiness = EngineReadiness()

  /// Fixed vocabulary for every run (`--compare`); nil = read `vocab.txt` as the app does.
  private let fixedVocabulary: [String]?

  public init(files: Files = Files(), vocabulary: [String]? = nil) { self.files = files; self.fixedVocabulary = vocabulary }

  private func vocabulary(_ o: EngineOptions = .default) -> [String] {
    o.vocabulary ?? fixedVocabulary ?? ((try? Vocabulary.load()) ?? Vocabulary.parse(Vocabulary.defaultText))
  }

  // MARK: loading

  /// Starts loading in the background (VAD + SenseVoice, then Whisper, then the cleanup model). Safe to call twice.
  /// Loading runs off the actor, so a dictation can run while the later models are still loading.
  public func start(skipCleanupModel: Bool = false) {
    guard loader == nil else { return }
    let files = self.files
    let timing = self.timing
    let fixedVocab = self.fixedVocabulary
    loader = Task.detached(priority: .userInitiated) { [weak self] in
      let tStart = DispatchTime.now()
      func stage(_ name: String) {
        guard timing else { return }
        let ms = Int((DispatchTime.now().uptimeNanoseconds - tStart.uptimeNanoseconds) / 1_000_000)
        FileHandle.standardError.write(Data("load: \(name) at \(ms) ms, rss \(Self.residentMegabytes()) MB\n".utf8))
      }
      func missing(_ u: URL) -> Bool { !FileManager.default.fileExists(atPath: u.path) }
      /// Re-checks each file against the stamp written when it was verified (a cheap stat; a re-hash if it changed)
      /// right before it loads. Returns a short menu line when a file was swapped or edited, else nil.
      func refused(_ urls: [URL], _ what: String) -> String? {
        for u in urls {
          do { try ModelIntegrity.verifyBeforeLoad(u, modelsDirectory: files.modelsDirectory) }
          catch { return "\(what) model file failed its check, not loading it (\((error as? ModelIntegrityError)?.description ?? "unreadable"))" }
        }
        return nil
      }
      // The cleanup model is the slowest to load: it loads beside the speech models instead of after them.
      let cleanupLoad = Task.detached(priority: .userInitiated) {
        if Task.isCancelled || skipCleanupModel || ProcessInfo.processInfo.environment["JUSTSAYIT_NO_LLM"] == "1" {
          return  // cleanup stays off
        }
        if missing(files.llm) { await self?.fail("cleanup model file is missing"); return }
        if let why = refused([files.llm], "Cleanup") { await self?.fail(why); return }
        do {
          let l = try LlamaBackend(modelPath: files.llm.path)
          // one tiny generation with the real spoken prompt: compiles the GPU kernels and fills the prompt cache
          if let p = try? buildCleanupPrompt(mode: .spoken, lang: "yue", vocab: fixedVocab ?? Self.currentVocabulary(), text: "你好，測試一下。") {
            _ = l.chat(system: p.system, user: p.user, maxTokens: 16)
          }
          await self?.set(llm: l)
          stage("llm")
        } catch { await self?.fail("\(error.localizedDescription)") }
      }
      // 1. VAD + SenseVoice
      if missing(files.vad) || missing(files.senseVoice) || missing(files.tokens) {
        await self?.fail("speech model files are missing")
      } else if let why = refused([files.vad, files.senseVoice, files.tokens], "Speech") {
        await self?.fail(why)
      } else {
        do {
          let v = try SileroVAD(modelPath: files.vad.path)
          let s = try SenseVoice(modelPath: files.senseVoice.path, tokensPath: files.tokens.path)
          await self?.set(vad: v, senseVoice: s)
          stage("speech")
        } catch { await self?.fail("\(error.localizedDescription)") }
      }
      // 2. Whisper
      if Task.isCancelled {
        // shutdown() was called: stop loading
      } else if missing(files.whisper) {
        await self?.fail("Whisper model file is missing")
      } else if let why = refused([files.whisper], "Whisper") {
        await self?.fail(why)
      } else {
        do { await self?.set(whisper: try WhisperBackend(modelPath: files.whisper.path)) }
        catch { await self?.fail("\(error.localizedDescription)") }
        stage("whisper")
      }
      await cleanupLoad.value
      await self?.finishLoading()
    }
  }

  /// Frees every model in the right order so the process can leave through a normal `exit()`. llama.cpp's and
  /// whisper.cpp's Metal devices assert in their static destructors when a model or context is still alive, which is
  /// why the app used `_exit`. Call this once, when the app quits (it waits for a model that is being loaded to
  /// finish, a few seconds at most), then call `exit(0)`. The engine cannot be used afterwards.
  public func shutdown() async {
    loader?.cancel()
    await loader?.value
    loader = nil
    llm?.release()
    llm = nil
    whisper?.release()
    whisper = nil
    senseVoice = nil
    vad = nil
    readiness = EngineReadiness()
    readiness.finished = true
  }

  private nonisolated static func currentVocabulary() -> [String] {
    (try? Vocabulary.load()) ?? Vocabulary.parse(Vocabulary.defaultText)
  }

  /// Reads the cleanup prompts for `mode` into the model ahead of the first dictation (a long prompt takes a few
  /// hundred ms the first time; after that it is cached, one copy for Chinese and one for the other languages).
  /// Call it when the app is idle: at start-up with the saved mode, and when the user changes the mode.
  public func prewarm(mode: Mode) {
    guard mode != .raw, let llm else { return }
    let m: CleanupMode = mode == .written ? .written : .spoken
    for (lang, text) in [("yue", "你好，測試一下。"), ("en", "Hello, this is a test.")] {
      if let p = try? buildCleanupPrompt(mode: m, lang: lang, vocab: vocabulary(), text: text) {
        _ = llm.chat(system: p.system, user: p.user, maxTokens: 1)
      }
    }
  }

  private func set(vad: SileroVAD, senseVoice: SenseVoice) { self.vad = vad; self.senseVoice = senseVoice; readiness.speech = true }
  private func set(whisper: WhisperBackend) { self.whisper = whisper; readiness.whisper = true }
  private func set(llm: LlamaBackend) { self.llm = llm; readiness.llm = true }
  private func fail(_ message: String) {
    readiness.errors.append(message)
    DiagnosticsLog.shared.error(.engine, "a model did not load: \(message)")
  }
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
  /// `languages` replaces the saved "Languages you speak" for this one run (Run again, voice check, `--compare`):
  /// nil = use the saved choice, [] = Auto, one code = that language without detection, several = pick among them
  /// (the first is Primary).
  ///
  /// `cloud` (nil = everything on this Mac, exactly as before): speech and/or cleanup go to the user's own provider or
  /// server. The VAD still runs here first (only the speech is uploaded). When a cloud call fails, that step runs on
  /// this Mac instead and `cloudNote` of the result says so: the dictation is never lost.
  public func transcribe(_ samples: [Float], mode: Mode, languages: [String]? = nil, options: EngineOptions = .default,
                         cloud: CloudPlan? = nil) async throws -> TranscriptionResult {
    guard let vad, let senseVoice else {
      throw EngineError.notReady(readiness.errors.last ?? "Loading models")
    }
    let t0 = DispatchTime.now()
    func ms(since t: DispatchTime) -> Int { Int((DispatchTime.now().uptimeNanoseconds - t.uptimeNanoseconds) / 1_000_000) }
    func empty() -> TranscriptionResult {
      TranscriptionResult(raw: "", text: "", lang: "", asrMs: ms(since: t0), llmMs: 0, cleaned: false, speechSeconds: 0)
    }

    // 1. VAD: keep the speech, with 0.2 s of padding either side of each piece
    var segs = vad.segments(in: samples)
    if !segs.isEmpty { segs = SileroVAD.extend(segs, in: samples) }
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
    var lang = ""
    var text = ""
    var alt: String?
    var tLang = 0
    var notes: [String] = []
    // "Languages you speak" (Settings), read for every dictation like the vocabulary: empty = Auto.
    let preferred = languages.map { LanguagePreference.normalized($0) } ?? LanguagePreference.stored()
    let vocab = vocabulary(options)
    /// The recognised text after the steps every path shares (Traditional script, spelling, numbers, sanitising).
    func finalText(_ t: String, lang: String) -> String {
      var t = t
      if isChinese(lang) { t = toTraditional(t) }
      if options.orthography { t = fixCantoneseOrthography(normalizeSpokenLetters(t)) }
      if options.itn { t = inverseTextNormalize(t) }
      return sanitize(t)
    }
    var cloudNotes: [String] = []
    var usedCloudSpeech = false
    var cloudText: String?
    if let ep = cloud?.dictate, let client = cloud?.client {
      // JustSayIt Cloud: our server recognises and tidies in one request. The VAD above already cut the silence.
      // Any failure (no internet, 429, an expired licence...) falls through to this Mac, with a note for the user.
      let single = preferred.count == 1 ? preferred[0] : nil
      let cloudVocab = vocab
      switch try await cloudAttempt({ try await client.dictate(speech, endpoint: ep, mode: mode.rawValue, language: single, vocab: cloudVocab) }) {
      case .failed(let why):
        cloudNotes.append(CloudStatus.fallbackLine(.speech, why))
        log("JustSayIt Cloud failed: \((why as? CloudError)?.errorDescription ?? "error"), using this Mac")
        DiagnosticsLog.shared.cloudFailure("JustSayIt Cloud speech failed, used this Mac", why)
      case .success(let d):
        var heard = Self.dropNonSpeechTags(d.raw)
        if isLikelyHallucination(text: heard, speechSeconds: speechSeconds) { heard = "" }
        let dLang = !d.lang.isEmpty ? d.lang : (single ?? CloudWire.guessLanguage(of: heard))
        let rawText = finalText(heard, lang: dLang)
        if CloudWire.isEmptyCloudFailure(cleaned: rawText, speechSeconds: speechSeconds) {
          cloudNotes.append(CloudStatus.fallbackLine(.speech, CloudError.badResponse("empty transcript")))
          log("JustSayIt Cloud returned nothing for \(String(format: "%.1f", speechSeconds)) s of speech, using this Mac")
        } else if rawText.isEmpty {
          return TranscriptionResult(raw: "", text: "", lang: dLang, asrMs: ms(since: t0), llmMs: 0, cleaned: false, speechSeconds: speechSeconds,
                                     notes: "cloud-dictate", usedCloudSpeech: true)
        } else {
          // Same safety net as a cloud tidy-up of the user's own: the reply must still look like the speech.
          func accept(_ r: CloudDictation) -> String? {
            guard mode != .raw, r.cleaned else { return nil }
            let candidate = sanitize(stripModelOutput(r.text))
            guard !candidate.isEmpty, looksSafe(raw: rawText, cleaned: candidate, lang: dLang) else { log("cloud tidy-up rejected, using raw"); return nil }
            return sanitize(isChinese(dLang) ? fixQuestionMark(toTraditional(candidate)) : candidate)
          }
          var out = rawText, cleaned = false
          if let c = accept(d) {
            if mode == .written, options.writtenGuard, !writtenKeepsContent(source: rawText, written: c, vocab: cloudVocab) {
              log("written rewrite changed the content, asking for the spoken cleanup")
              if case .success(let d2) = try await cloudAttempt({ try await client.dictate(speech, endpoint: ep, mode: Mode.spoken.rawValue, language: single, vocab: cloudVocab) }),
                 let c2 = accept(d2) { out = c2; cleaned = true }
            } else { out = c; cleaned = true }
          }
          if options.itn { out = inverseTextNormalize(out) }
          let asrMs = ms(since: t0)
          log("[\(dLang)] cloud \(asrMs)ms (server \(d.serverMs)ms) | \(rawText.unicodeScalars.count) -> \(out.unicodeScalars.count) chars\(cleaned ? " cleaned" : "")")
          return TranscriptionResult(raw: rawText, text: out, lang: dLang, asrMs: asrMs, llmMs: 0, cleaned: cleaned, speechSeconds: speechSeconds,
                                     notes: (notes + ["cloud-dictate"]).joined(separator: "; "), cloudNote: "", usedCloudSpeech: true, usedCloudCleanup: cleaned)
        }
      }
    }
    if let ep = cloud?.speech, let client = cloud?.client {
      // Cloud speech: one language when exactly one is set, else the provider detects it.
      let single = preferred.count == 1 ? preferred[0] : nil
      switch try await cloudAttempt({ try await client.transcribe(speech, endpoint: ep, language: single) }) {
      case .success(let t):
        var t = Self.dropNonSpeechTags(t)
        if isLikelyHallucination(text: t, speechSeconds: speechSeconds) { t = "" }
        let cloudLang = single ?? CloudWire.guessLanguage(of: t)
        if CloudWire.isEmptyCloudFailure(cleaned: finalText(t, lang: cloudLang), speechSeconds: speechSeconds) {
          // Real speech came back as nothing: a failed call (a blocked or odd reply), not silence. This Mac recognises it.
          let why = CloudError.badResponse("empty transcript")
          cloudNotes.append(CloudStatus.fallbackLine(.speech, why))
          log("cloud speech returned nothing for \(String(format: "%.1f", speechSeconds)) s of speech, using this Mac")
        } else {
          cloudText = t
          lang = cloudLang
          usedCloudSpeech = true
          notes.append("cloud-asr")
        }
      case .failed(let why):
        cloudNotes.append(CloudStatus.fallbackLine(.speech, why))
        log("cloud speech failed: \((why as? CloudError)?.errorDescription ?? "error"), using this Mac")
        DiagnosticsLog.shared.cloudFailure("cloud speech failed, used this Mac", why)
      }
    }
    if let cloudText {
      text = cloudText
      tLang = ms(since: t0)
    } else if let whisper {
      // Language detection costs ~60 ms (short audio context, see WhisperBackend). Running SenseVoice beside it
      // "just in case" was tried: it saves ~70 ms for Chinese but slows Whisper's decode by 70-130 ms for the rest.
      var probs: [String: Float] = [:]
      if preferred.count == 1 {
        lang = preferred[0]  // one language: nothing to detect, so the ~60 ms is saved
      } else {
        probs = whisper.detectLanguage(speech)
        lang = chooseLanguage(probs: probs, preferred: preferred)
      }
      tLang = ms(since: t0)
      let chineseProb = (probs["zh"] ?? 0) + (probs["yue"] ?? 0)
      if options.dump {
        notes.append(String(format: "p yue %.2f zh %.2f en %.2f", probs["yue"] ?? 0, probs["zh"] ?? 0, probs["en"] ?? 0))
      }
      if usesSenseVoice(lang) {
        var altText: String?
        if options.chineseASR == .senseVoice, options.fusion {
          // Whisper on its own thread while SenseVoice runs here
          let wl = options.whisperChineseLanguage ?? lang
          let prompt = Self.whisperPrompt(vocab: vocab, limit: options.whisperVocabLimit, hint: false, chinese: true)
          let box = WhisperBox(speech: speech, lang: wl, prompt: prompt, backend: whisper)
          let t = Task.detached { box.run() }
          text = senseVoice.run(speech).text
          let r = await t.value
          var a = Self.dropNonSpeechTags(r.text)
          if isLikelyHallucination(text: a, speechSeconds: speechSeconds) { a = "" }
          altText = a.isEmpty ? nil : toTraditional(a)
          if options.dump { notes.append(String(format: "fuse wh-%@ lp %.2f", wl, r.avgLogProb)) }
        } else if options.chineseASR == .whisper {
          let wl = options.whisperChineseLanguage ?? lang
          let r = whisper.transcribeScored(speech, lang: wl, prompt: Self.whisperPrompt(vocab: vocab, limit: options.whisperVocabLimit, hint: options.whisperHint, chinese: true))
          text = Self.dropNonSpeechTags(r.text)
          if isLikelyHallucination(text: text, speechSeconds: speechSeconds) { text = "" }
          if options.dump { notes.append(String(format: "wh-%@ lp %.2f", wl, r.avgLogProb)) }
        } else {
          text = senseVoice.run(speech).text
        }
        alt = altText
        // Clip said in English but sent to the Chinese path: let Whisper try English too, and keep the better text.
        let englishAllowed = preferred.isEmpty || preferred.contains("en")
        if options.latinReroute, shouldTryEnglish(chineseText: text, chineseProb: chineseProb, englishProb: probs["en"] ?? 0, englishAllowed: englishAllowed) {
          let r = whisper.transcribeScored(speech, lang: "en", prompt: Self.whisperPrompt(vocab: vocab, limit: options.whisperVocabLimit, hint: false, chinese: false))
          let en = Self.dropNonSpeechTags(r.text)
          let win = preferEnglish(englishText: en, englishLogProb: r.avgLogProb, englishProb: probs["en"] ?? 0)
          if options.dump { notes.append(String(format: "re-en lp %.2f latin %.2f %@", r.avgLogProb, latinShare(en), win ? "WIN" : "keep")) }
          if win { text = en; lang = "en"; alt = nil }
        } else if options.dump, options.latinReroute {
          notes.append("re-en skipped")
        }
      } else {
        text = whisper.transcribe(speech, lang: lang, prompt: Self.whisperPrompt(vocab: vocab, limit: 150, hint: false, chinese: false))
        text = Self.dropNonSpeechTags(text)
        if isLikelyHallucination(text: text, speechSeconds: speechSeconds) { text = "" }
      }
    } else {  // Whisper not loaded yet: SenseVoice alone, with the language it reports
      let r = senseVoice.run(speech)
      text = r.text
      // With "Languages you speak" set, the reported language is kept inside that set when SenseVoice can do any of it.
      lang = LanguagePreference.restrictSenseVoice(reported: r.lang, preferred: preferred)
        ?? (["zh", "yue", "en", "ja", "ko"].contains(r.lang) ? r.lang : "zh")
    }
    let raw = finalText(text, lang: lang)
    let asrMs = ms(since: t0)
    if timing { log("timing: vad \(tVad) ms, +lang \(tLang - tVad) ms, +asr \(asrMs - max(tLang, tVad)) ms") }
    if raw.isEmpty {
      return TranscriptionResult(raw: "", text: "", lang: lang, asrMs: asrMs, llmMs: 0, cleaned: false, speechSeconds: speechSeconds, notes: notes.joined(separator: "; "),
                                 cloudNote: cloudNotes.joined(separator: " "), usedCloudSpeech: usedCloudSpeech)
    }

    // 4. cleanup: the cloud model when one is set (a failure falls back to the local model), else the local model
    var out = raw, cleaned = false, llmMs = 0, usedCloudCleanup = false
    if mode != .raw, raw.unicodeScalars.count >= 6 {
      let t1 = DispatchTime.now()
      var handled = false
      if let ep = cloud?.cleanup, let client = cloud?.client {
        switch try await cloudAttempt({ try await self.cleanupViaCloud(raw, lang: lang, mode: mode, options: options, endpoint: ep, client: client) }) {
        case .success(let c):
          handled = true   // a reply the guard rejected keeps the raw text, like the local model does
          usedCloudCleanup = true
          if let c { out = c; cleaned = true }
        case .failed(let why):
          cloudNotes.append(CloudStatus.fallbackLine(.cleanup, why, usedLocal: llm != nil))
          log("cloud cleanup failed: \((why as? CloudError)?.errorDescription ?? "error"), using this Mac")
          DiagnosticsLog.shared.cloudFailure("cloud cleanup failed, used this Mac", why)
        }
      }
      if !handled, llm != nil, let c = cleanup(raw, lang: lang, mode: mode, options: options, alt: alt) { out = c; cleaned = true }
      llmMs = ms(since: t1)
    }
    if options.itn { out = inverseTextNormalize(out) }
    log("[\(lang)] asr \(asrMs)ms llm \(llmMs)ms | \(raw.unicodeScalars.count) -> \(out.unicodeScalars.count) chars\(cleaned ? " cleaned" : "")")
    #if DEBUG
    if debug { log("  raw=\(raw) text=\(out)") }
    #endif
    return TranscriptionResult(raw: raw, text: out, lang: lang, asrMs: asrMs, llmMs: llmMs, cleaned: cleaned, speechSeconds: speechSeconds, notes: notes.joined(separator: "; "),
                               cloudNote: cloudNotes.joined(separator: " "), usedCloudSpeech: usedCloudSpeech, usedCloudCleanup: usedCloudCleanup)
  }

  /// The words that go into Whisper's initial prompt: the first `limit` vocabulary words, and for Chinese an optional
  /// Cantonese hint sentence in front (it nudges Whisper to Traditional characters and spoken Cantonese wording).
  nonisolated static func whisperPrompt(vocab: [String], limit: Int, hint: Bool, chinese: Bool) -> String {
    var words: [String] = []
    var chars = 0
    for w in vocab.prefix(limit) {
      chars += w.count + 2
      if chars > 700 { break }   // Whisper keeps only the last ~220 prompt tokens
      words.append(w)
    }
    let list = words.joined(separator: ", ")
    if chinese && hint { return "以下係廣東話同英文夾雜嘅對話，用繁體中文。" + list }
    return list
  }

  /// Runs only the cleanup model on text that is already transcribed (the same prompt, model and guard as `transcribe`).
  /// Returns nil when the model is not loaded, the mode is raw, or the guard rejected the result.
  public func cleanup(_ raw: String, lang: String, mode: Mode, options: EngineOptions = .default, alt: String? = nil) -> String? {
    guard mode != .raw, let llm else { return nil }
    let vocab = vocabulary(options)
    func run(_ m: CleanupMode) -> String? {
      do {
        let p = try buildCleanupPrompt(mode: m, lang: lang, vocab: vocab, text: raw, alt: alt)
        guard let gen = llm.chat(system: p.system, user: p.user, maxTokens: max(64, raw.unicodeScalars.count * 3)) else { return nil }
        let candidate = sanitize(stripModelOutput(gen))
        guard looksSafe(raw: raw, cleaned: candidate, lang: lang) else {
          #if DEBUG
          log("cleanup rejected, using raw" + (debug ? ": \(candidate)" : ""))
          #else
          log("cleanup rejected, using raw")
          #endif
          return nil
        }
        return sanitize(isChinese(lang) ? fixQuestionMark(toTraditional(candidate)) : candidate)
      } catch {
        #if DEBUG
        log("cleanup error: \(debug ? "\(error)" : "prompt")")
        #else
        log("cleanup error: prompt")
        #endif
        return nil
      }
    }
    if mode == .written {
      if let w = run(.written) {
        if !options.writtenGuard || writtenKeepsContent(source: raw, written: w, vocab: vocab) { return w }
        log("written rewrite changed the content, using the spoken cleanup")
      }
      return options.writtenGuard ? run(.spoken) : nil
    }
    return run(.spoken)
  }

  /// Cleanup by a cloud chat model: the same prompts, vocabulary, safety guard and written-mode logic as the local model.
  /// Throws on a network / HTTP error (the caller falls back to the local model); nil = the reply was rejected by the guard.
  private func cleanupViaCloud(_ raw: String, lang: String, mode: Mode, options: EngineOptions, endpoint: CloudEndpoint, client: CloudClient) async throws -> String? {
    let vocab = vocabulary(options)
    func run(_ m: CleanupMode) async throws -> String? {
      let p = try buildCleanupPrompt(mode: m, lang: lang, vocab: vocab, text: raw)
      let reply = try await client.chat(system: p.system, user: p.user, endpoint: endpoint)
      let candidate = sanitize(stripModelOutput(reply))
      guard !candidate.isEmpty, looksSafe(raw: raw, cleaned: candidate, lang: lang) else {
        log("cloud cleanup rejected, using raw")
        return nil
      }
      return sanitize(isChinese(lang) ? fixQuestionMark(toTraditional(candidate)) : candidate)
    }
    if mode == .written {
      if let w = try await run(.written) {
        if !options.writtenGuard || writtenKeepsContent(source: raw, written: w, vocab: vocab) { return w }
        log("written rewrite changed the content, using the spoken cleanup")
      }
      return options.writtenGuard ? try await run(.spoken) : nil
    }
    return try await run(.spoken)
  }

  /// Whisper writes "[BLANK_AUDIO]", "(music)" and similar for non-speech; a transcript that is only that is empty.
  nonisolated static func dropNonSpeechTags(_ t: String) -> String {
    let s = t.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.range(of: #"^[\[\(\*♪][^\]\)]*[\]\)\*♪]?$"#, options: .regularExpression) != nil { return "" }
    return s
  }

  /// Resident memory of this process in MB (for the timing log).
  nonisolated static func residentMegabytes() -> Int {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
    let r = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
      }
    }
    return r == KERN_SUCCESS ? Int(info.resident_size / 1_048_576) : -1
  }

  private nonisolated func log(_ s: String) {
    FileHandle.standardError.write(Data((s + "\n").utf8))
  }
}

/// Carries the Whisper call to another thread (the backend serialises its own use; only one run at a time per engine).
private final class WhisperBox: @unchecked Sendable {
  let speech: [Float], lang: String, prompt: String, backend: WhisperBackend
  init(speech: [Float], lang: String, prompt: String, backend: WhisperBackend) {
    self.speech = speech; self.lang = lang; self.prompt = prompt; self.backend = backend
  }
  func run() -> WhisperBackend.Scored { backend.transcribeScored(speech, lang: lang, prompt: prompt) }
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
