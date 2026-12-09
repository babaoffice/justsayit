import CSherpaOnnx
import Foundation
import JSICore

// The iPhone's version of the Mac's SpeechEngine: Silero VAD + SenseVoice on this phone (optional download), or the
// user's own cloud provider for speech, then the shared text rules from JSICore (Traditional Chinese, Cantonese
// spelling, numbers) and optional cloud tidy-up. No local LLM, no Whisper on the phone this round.
//
// `SileroVAD` and `SenseVoice` come straight from the Mac app's `app/Sources/JSIEngine/SherpaBackend.swift`
// (project.yml compiles that file into the iOS target), so the iPhone and the Mac run the same recogniser code.

enum EngineError: Error, LocalizedError {
  case loadFailed(String)
  case notReady(String)

  var errorDescription: String? {
    switch self {
    case .loadFailed(let w): return "Could not load the \(w) model"
    case .notReady(let w): return w
    }
  }
}

struct Transcript: Equatable {
  /// The recogniser's text after the shared rules, before tidy-up.
  var raw: String
  /// What to paste: the tidied text, or `raw` when tidy-up was off, failed or was rejected by the guard.
  var text: String
  var lang: String
  var speechSeconds: Double
  /// "device" or "cloud".
  var via: String
  /// A short line for the user when a cloud step failed ("Cloud failed: timed out. Used this iPhone.").
  var note: String
  var asrMs: Int
}

/// Where the model files are (same layout and manifest ids as the Mac).
struct ModelFiles {
  /// Only what the iPhone uses: the tiny VAD (installed quietly) and SenseVoice (optional).
  static func manifest() throws -> ModelManifest {
    let all = try ModelManifest.bundled()
    return ModelManifest(entries: all.entries.filter { ["vad", "sensevoice", "sensevoice-tokens"].contains($0.id) })
  }
  static func vadManifest() throws -> ModelManifest {
    ModelManifest(entries: try manifest().entries.filter { $0.id == "vad" })
  }

  let directory: URL
  let manifest: ModelManifest

  init(directory: URL = JSIPaths.modelsDirectory) throws {
    self.directory = directory
    self.manifest = try Self.manifest()
  }

  func url(_ id: String) -> URL { directory.appendingPathComponent(manifest.entry(id)!.relativePath) }
  var vad: URL { url("vad") }
  var senseVoice: URL { url("sensevoice") }
  var tokens: URL { url("sensevoice-tokens") }

  /// A cheap check (sizes only, nothing is hashed): is this file there at the size the manifest says?
  func isInstalled(_ ids: [String]) -> Bool {
    ids.allSatisfy { id in
      guard let e = manifest.entry(id), let bytes = e.bytes,
            let size = (try? FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent(e.relativePath).path))?[.size] as? Int64
      else { return false }
      return size == bytes
    }
  }
  var vadInstalled: Bool { isInstalled(["vad"]) }
  var speechInstalled: Bool { isInstalled(["vad", "sensevoice", "sensevoice-tokens"]) }

  /// Bytes on disk for the speech model (for Settings).
  var speechBytes: Int64 { manifest.entries.filter { $0.id != "vad" }.reduce(0) { $0 + ((try? FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent($1.relativePath).path))?[.size] as? Int64 ?? 0) } }
  static let speechDownloadBytes: Int64 = 239_233_841 + 315_894 + 2_313_101
}

actor SpeechPipeline {
  private let files: ModelFiles
  private var vad: SileroVAD?
  private var senseVoice: SenseVoice?

  init(files: ModelFiles) { self.files = files }

  var hasVAD: Bool { vad != nil }
  var hasSenseVoice: Bool { senseVoice != nil }

  /// Loads the VAD when its file is installed and verified. Safe to call again.
  func loadVAD() {
    guard vad == nil, files.vadInstalled else { return }
    do {
      try ModelIntegrity.verifyBeforeLoad(files.vad, modelsDirectory: files.directory, manifest: files.manifest)
      vad = try SileroVAD(modelPath: files.vad.path)
    } catch { vad = nil }
  }

  /// Loads SenseVoice (and the VAD). Throws a short sentence when a file is missing, changed or will not load.
  func loadSenseVoice() throws {
    loadVAD()
    guard senseVoice == nil else { return }
    guard files.speechInstalled else { throw EngineError.notReady("The on-device model is not downloaded") }
    for u in [files.senseVoice, files.tokens] {
      do { try ModelIntegrity.verifyBeforeLoad(u, modelsDirectory: files.directory, manifest: files.manifest) }
      catch { throw EngineError.notReady("Model file failed its check: \((error as? ModelIntegrityError)?.description ?? "unreadable")") }
    }
    senseVoice = try SenseVoice(modelPath: files.senseVoice.path, tokensPath: files.tokens.path, threads: 4)
  }

  func unloadSenseVoice() { senseVoice = nil }

  // MARK: transcribing

  /// 16 kHz mono Float32 samples in, text out.
  /// - Parameters:
  ///   - languages: the languages the user speaks, primary first (SenseVoice codes: yue, zh, en). Empty = auto.
  ///   - plan: what may go to the cloud (nil = everything stays on this phone).
  ///   - style: the tidy-up style when `plan.cleanup` is set.
  ///   - allowDeviceFallback: when the cloud speech call fails, run SenseVoice if it is installed.
  func transcribe(_ samples: [Float], languages: [String], plan: CloudPlan?, style: TidyStyle,
                  allowDeviceFallback: Bool) async throws -> Transcript {
    let t0 = DispatchTime.now()
    func ms() -> Int { Int((DispatchTime.now().uptimeNanoseconds - t0.uptimeNanoseconds) / 1_000_000) }
    func empty(_ note: String = "") -> Transcript {
      Transcript(raw: "", text: "", lang: "", speechSeconds: 0, via: "device", note: note, asrMs: ms())
    }

    // 1. keep the speech, 0.2 s of padding either side of each piece (the Mac's rule). Without the VAD file: an
    // energy gate, so silence is never sent to a provider (Whisper invents "Thank you." from silence).
    let speech: [Float]
    if let vad {
      var segs = vad.segments(in: samples)
      if !segs.isEmpty { segs = SileroVAD.extend(segs, in: samples) }
      if segs.isEmpty { return empty() }
      let pad = 3200
      var merged: [Range<Int>] = []
      for s in segs {
        let r = max(0, s.lowerBound - pad)..<min(samples.count, s.upperBound + pad)
        if let last = merged.last, r.lowerBound <= last.upperBound {
          merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, r.upperBound)
        } else { merged.append(r) }
      }
      var out: [Float] = []
      for r in merged { out.append(contentsOf: samples[r]) }
      speech = out
    } else {
      guard Self.hasSound(samples) else { return empty() }
      speech = samples
    }
    let speechSeconds = Double(speech.count) / 16000
    let preferred = LanguagePreference.normalized(languages)

    // 2. recognise: cloud first when the plan has a speech endpoint, else (or on failure) this phone
    var notes: [String] = []
    var text = "", lang = "", via = "device"
    var done = false
    // JustSayIt Cloud: our server recognises and tidies in one request (the same Worker route as the Mac app). Any failure
    // falls through to this phone's model when it is installed, else the error is shown.
    if let ep = plan?.dictate, let client = plan?.client {
      let single = preferred.count == 1 ? preferred[0] : nil
      let vocab = Vocabulary.parse(Vocabulary.defaultText)
      let mode = style == .off ? "raw" : style.rawValue
      switch try await cloudAttempt({ try await client.dictate(speech, endpoint: ep, mode: mode, language: single, vocab: vocab) }) {
      case .failed(let why):
        if allowDeviceFallback, files.speechInstalled {
          notes.append(CloudStatus.fallbackLine(.speech, why).replacingOccurrences(of: "this Mac", with: "this iPhone"))
        } else {
          throw why
        }
      case .success(let d):
        var heard = Self.dropNonSpeechTags(d.raw)
        if isLikelyHallucination(text: heard, speechSeconds: speechSeconds) { heard = "" }
        let dLang = !d.lang.isEmpty ? d.lang : (single ?? CloudWire.guessLanguage(of: heard))
        let rawText = Self.finalText(heard, lang: dLang)
        if CloudWire.isEmptyCloudFailure(cleaned: rawText, speechSeconds: speechSeconds) {
          let line = CloudStatus.fallbackLine(.speech, CloudError.badResponse("empty transcript"))
          if allowDeviceFallback, files.speechInstalled { notes.append(line.replacingOccurrences(of: "this Mac", with: "this iPhone")) }
          else { throw CloudError.badResponse("empty transcript") }
        } else if rawText.isEmpty {
          return Transcript(raw: "", text: "", lang: dLang, speechSeconds: speechSeconds, via: "cloud", note: "", asrMs: ms())
        } else {
          // The same safety net as the Mac: the tidied text must still look like the speech.
          func accept(_ r: CloudDictation) -> String? {
            guard style != .off, r.cleaned else { return nil }
            let c = sanitize(stripModelOutput(r.text))
            guard !c.isEmpty, looksSafe(raw: rawText, cleaned: c, lang: dLang) else { return nil }
            return sanitize(isChinese(dLang) ? fixQuestionMark(toTraditional(c)) : c)
          }
          var out = rawText
          if let c = accept(d) {
            if style == .written, !writtenKeepsContent(source: rawText, written: c, vocab: vocab) {
              // The rewrite changed the content: ask for the spoken cleanup instead.
              if case .success(let d2) = try await cloudAttempt({ try await client.dictate(speech, endpoint: ep, mode: "spoken", language: single, vocab: vocab) }),
                 let c2 = accept(d2) { out = c2 }
            } else { out = c }
          }
          out = inverseTextNormalize(out)
          return Transcript(raw: rawText, text: out, lang: dLang, speechSeconds: speechSeconds, via: "cloud", note: "", asrMs: ms())
        }
      }
    }
    if let ep = plan?.speech, let client = plan?.client {
      let single = preferred.count == 1 ? preferred[0] : nil
      switch try await cloudAttempt({ try await client.transcribe(speech, endpoint: ep, language: single) }) {
      case .success(let t0text):
        var t = Self.dropNonSpeechTags(t0text)
        if isLikelyHallucination(text: t, speechSeconds: speechSeconds) { t = "" }
        let cloudLang = single ?? CloudWire.guessLanguage(of: t)
        if CloudWire.isEmptyCloudFailure(cleaned: Self.finalText(t, lang: cloudLang), speechSeconds: speechSeconds) {
          notes.append(CloudStatus.fallbackLine(.speech, CloudError.badResponse("empty transcript"), usedLocal: false)
            .replacingOccurrences(of: " Pasted without cleanup.", with: ""))
        } else {
          text = t; lang = cloudLang; via = "cloud"; done = true
        }
      case .failed(let why):
        if allowDeviceFallback, files.speechInstalled {
          notes.append(CloudStatus.fallbackLine(.speech, why).replacingOccurrences(of: "this Mac", with: "this iPhone"))
        } else {
          throw why
        }
      }
    }
    if !done {
      if senseVoice == nil { try loadSenseVoice() }
      guard let sv = senseVoice else { throw EngineError.notReady("The on-device model is not downloaded") }
      let r = sv.run(speech)
      text = r.text
      lang = LanguagePreference.restrictSenseVoice(reported: r.lang, preferred: preferred)
        ?? (["zh", "yue", "en", "ja", "ko"].contains(r.lang) ? r.lang : "zh")
      via = "device"
    }
    let raw = Self.finalText(text, lang: lang)
    let asrMs = ms()
    if raw.isEmpty {
      return Transcript(raw: "", text: "", lang: lang, speechSeconds: speechSeconds, via: via, note: notes.joined(separator: " "), asrMs: asrMs)
    }

    // 3. tidy-up by the user's cloud model (a failure keeps the raw text)
    var out = raw
    if style != .off, raw.unicodeScalars.count >= 6, let ep = plan?.cleanup, let client = plan?.client {
      switch try await cloudAttempt({ try await Self.tidy(raw, lang: lang, style: style, endpoint: ep, client: client) }) {
      case .success(let c): if let c { out = c }
      case .failed(let why): notes.append(CloudStatus.fallbackLine(.cleanup, why, usedLocal: false))
      }
    }
    out = inverseTextNormalize(out)
    return Transcript(raw: raw, text: out, lang: lang, speechSeconds: speechSeconds, via: via,
                      note: notes.joined(separator: " "), asrMs: asrMs)
  }

  // MARK: text steps (the same ones the Mac applies)

  /// Traditional script, Cantonese spelling, spoken letters, numbers, sanitising.
  static func finalText(_ t: String, lang: String) -> String {
    var t = t
    if isChinese(lang) { t = toTraditional(t) }
    t = fixCantoneseOrthography(normalizeSpokenLetters(t))
    t = inverseTextNormalize(t)
    return sanitize(t)
  }

  /// Whisper writes "[BLANK_AUDIO]", "(music)" for non-speech; a transcript that is only that is empty.
  static func dropNonSpeechTags(_ t: String) -> String {
    let s = t.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.range(of: #"^[\[\(\*♪][^\]\)]*[\]\)\*♪]?$"#, options: .regularExpression) != nil { return "" }
    return s
  }

  /// True when some part of the recording is louder than room noise.
  static func hasSound(_ samples: [Float]) -> Bool {
    let frame = 512
    guard samples.count >= frame else { return false }
    var loudest: Float = 0
    var i = 0
    while i + frame <= samples.count {
      var sum: Float = 0
      for j in i..<(i + frame) { sum += samples[j] * samples[j] }
      loudest = max(loudest, (sum / Float(frame)).squareRoot())
      i += frame
    }
    return loudest > 0.006
  }

  /// The Mac's `cleanupViaCloud`: one chat call, the shared guard, nil when the reply is rejected (keep the raw text).
  static func tidy(_ raw: String, lang: String, style: TidyStyle, endpoint: CloudEndpoint, client: CloudClient) async throws -> String? {
    let vocab = Vocabulary.parse(Vocabulary.defaultText)
    func run(_ m: CleanupMode) async throws -> String? {
      let p = try buildCleanupPrompt(mode: m, lang: lang, vocab: vocab, text: raw)
      let reply = try await client.chat(system: p.system, user: p.user, endpoint: endpoint)
      let candidate = sanitize(stripModelOutput(reply))
      guard !candidate.isEmpty, looksSafe(raw: raw, cleaned: candidate, lang: lang) else { return nil }
      return sanitize(isChinese(lang) ? fixQuestionMark(toTraditional(candidate)) : candidate)
    }
    return try await run(style == .written ? .written : .spoken)
  }
}
