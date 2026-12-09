import Foundation
import JSICore
import JSIEngine

/// `JustSayIt --compare <dir-or-files…> [--prefer=yue,en]… [--mode=spoken|written|raw]
///                      [--vocab=FILE] [--cfg=NAME,key=value,…]…`
///
/// `--cfg` runs a named experiment instead of the Auto / `--prefer` rows (keys below); `--vocab=FILE` is the word list
/// for every run (one word per line, a tab and a count after the word is ignored; the saved vocab.txt is never read).
/// Keys: `prefer=yue+en` (languages, `auto` for none), `mode=spoken|written|raw`, `asr=sv|wh`, `wl=yue|zh` (Whisper's
/// language for Chinese), `wvocab=N` (words in Whisper's prompt), `hint=1`, `reroute=1`, `orth=1`, `itn=1`, `guard=1`,
/// `prompt=DIR` (prompt files to use instead of the built-in ones), `vocab=FILE|none`, `dump=1` (routing details in
/// the last column). Rows then get the config name, and a `raw` column (the text before cleanup) and `notes` follow `text`.
///
/// A hidden A/B tool: runs every audio file (wav, m4a, mp3, caf, aac, flac; a folder is read for those, not into
/// sub-folders) through the in-process engine once with Auto (all languages) and once per `--prefer` set, and prints a
/// tab-separated table to stdout:
///
///     file  seconds  config  lang  asr_ms  llm_ms  text
///
/// `config` is `auto`, `prefer:yue,en` (the first is Primary), or `saved` (`--prefer=saved`: the choice saved in
/// Settings, read only). The first file is transcribed once beforehand to warm the models up, so timings are fair.
/// Progress and problems go to stderr. It never writes history, recordings, statistics or defaults, starts no hotkey
/// and no window, and exits (0, or 1 when a file failed) when done. Models are read from the normal models folder.
enum Compare {
  static let extensions: Set<String> = ["wav", "m4a", "mp3", "caf", "aac", "flac"]

  struct Options {
    var paths: [String] = []
    var prefer: [[String]?] = []   // nil = saved choice
    var mode: Mode = .spoken
    var vocabFile: String?
    var cfgs: [Cfg] = []
    var cloud = false   // --cloud: use the Models page's cloud settings (default: everything stays on this Mac)
  }

  struct Cfg {
    var name: String
    var prefer: [String] = []
    var mode: Mode?
    var promptDir: String?
    var vocabFile: String??
    var options: EngineOptions = { var o = EngineOptions(); o.fusion = false; o.orthography = false; o.itn = false; return o }()
  }

  static func parseCfg(_ spec: String) -> Cfg {
    let parts = spec.split(separator: ",", omittingEmptySubsequences: true).map(String.init)
    var c = Cfg(name: parts.first ?? "cfg")
    for kv in parts.dropFirst() {
      let p = kv.split(separator: "=", maxSplits: 1).map(String.init)
      guard p.count == 2 else { continue }
      switch p[0] {
      case "prefer": c.prefer = p[1] == "auto" ? [] : LanguagePreference.normalized(p[1].split(separator: "+").map(String.init))
      case "mode": c.mode = Mode(rawValue: p[1])
      case "asr": c.options.chineseASR = p[1].hasPrefix("wh") ? .whisper : .senseVoice
      case "wl": c.options.whisperChineseLanguage = p[1]
      case "wvocab": c.options.whisperVocabLimit = Int(p[1]) ?? 40
      case "hint": c.options.whisperHint = p[1] == "1"
      case "reroute": c.options.latinReroute = p[1] == "1"
      case "fusion": c.options.fusion = p[1] == "1"
      case "orth": c.options.orthography = p[1] == "1"
      case "itn": c.options.itn = p[1] == "1"
      case "guard": c.options.writtenGuard = p[1] == "1"
      case "dump": c.options.dump = p[1] == "1"
      case "prompt": c.promptDir = p[1]
      case "vocab": c.vocabFile = .some(p[1] == "none" ? nil : p[1])
      default: FileHandle.standardError.write(Data("unknown cfg key: \(p[0])\n".utf8))
      }
    }
    return c
  }

  /// A word list file: one word per line; text after a tab (a count) is ignored.
  static func words(from path: String) -> [String] {
    let text = (try? String(contentsOfFile: (path as NSString).expandingTildeInPath, encoding: .utf8)) ?? ""
    return text.split(whereSeparator: \.isNewline).map { String($0.split(separator: "\t").first ?? "").trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
  }

  static func parse(_ args: [String]) -> Options {
    var o = Options()
    guard let i = args.firstIndex(of: "--compare") else { return o }
    for a in args[(i + 1)...] {
      if a.hasPrefix("--prefer=") {
        let v = String(a.dropFirst("--prefer=".count))
        if v == "saved" { o.prefer.append(nil) }
        else { o.prefer.append(LanguagePreference.normalized(v.split(separator: ",").map(String.init))) }
      } else if a.hasPrefix("--vocab=") {
        o.vocabFile = String(a.dropFirst("--vocab=".count))
      } else if a.hasPrefix("--cfg=") {
        o.cfgs.append(parseCfg(String(a.dropFirst("--cfg=".count))))
      } else if a == "--cloud" {
        o.cloud = true
      } else if a.hasPrefix("--mode=") {
        o.mode = Mode(rawValue: String(a.dropFirst("--mode=".count))) ?? .spoken
      } else if !a.hasPrefix("--") {
        o.paths.append(a)
      }
    }
    return o
  }

  /// The audio files named on the command line, folders expanded, in a stable order.
  static func files(from paths: [String]) -> [URL] {
    let fm = FileManager.default
    var out: [URL] = []
    for p in paths {
      var isDir: ObjCBool = false
      let url = URL(fileURLWithPath: (p as NSString).expandingTildeInPath)
      guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
        FileHandle.standardError.write(Data("not found: \(p)\n".utf8)); continue
      }
      if isDir.boolValue {
        let names = ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).sorted()
        out += names.filter { extensions.contains(($0 as NSString).pathExtension.lowercased()) && !$0.hasPrefix(".") }
          .map { url.appendingPathComponent($0) }
      } else {
        out.append(url)
      }
    }
    return out
  }

  static func label(_ prefer: [String]?) -> String {
    guard let prefer else { return "saved" }
    return prefer.isEmpty ? "auto" : "prefer:" + prefer.joined(separator: ",")
  }

  static func cell(_ s: String) -> String {
    s.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
  }

  /// Runs the comparison and returns the exit code. Blocks until done (called before any UI starts).
  static func run(args: [String]) -> Int32 {
    let o = parse(args)
    let files = files(from: o.paths)
    guard !files.isEmpty else {
      FileHandle.standardError.write(Data("usage: JustSayIt --compare <dir-or-files…> [--prefer=yue,en]… [--mode=spoken|written|raw]\n".utf8))
      return 2
    }
    var configs: [[String]?] = o.cfgs.isEmpty ? [[]] : []   // Auto first
    if o.cfgs.isEmpty { configs += o.prefer }
    var code: Int32 = 0
    let sem = DispatchSemaphore(value: 0)
    Task {
      // The word list is fixed for the whole run: --compare never reads the saved vocab.txt.
      // Audio and text stay on this Mac unless `--cloud` is given: then the Models page settings (provider, key) are used.
      func plan(_ mode: Mode) -> CloudPlan? { o.cloud ? ModelConfig.shared.cloudPlan(for: mode) : nil }
      if o.cloud { FileHandle.standardError.write(Data("--cloud: the audio is sent to the provider or server chosen on the Models page\n".utf8)) }
      let baseVocab = o.vocabFile.map { words(from: $0) } ?? Vocabulary.parse(Vocabulary.defaultText)
      let engine = SpeechEngine(files: SpeechEngine.Files(), vocabulary: baseVocab)
      do {
        await engine.start()
        try await engine.waitUntilReady(cleanup: o.mode != .raw)
        print(["file", "seconds", "config", "lang", "asr_ms", "llm_ms", "text"].joined(separator: "\t") + (o.cfgs.isEmpty ? "" : "\traw\tnotes"))
        var warmed = false
        // --cfg runs go config by config (every file for one config, then the next), so the cleanup model's prompt
        // cache stays warm as in a real session; each config is warmed up on the first file before it is timed.
        for cfg in o.cfgs {
          var opts = cfg.options
          if let vf = cfg.vocabFile { opts.vocabulary = vf.map { words(from: $0) } ?? [] }
          Prompts.overrideDirectory = cfg.promptDir.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
          defer { Prompts.overrideDirectory = nil }
          var warm = false
          for url in files {
            do {
              let samples = try RecordingStore.samples(from: url)
              if !warm {
                warm = true
                _ = try await engine.transcribe(samples, mode: cfg.mode ?? o.mode, languages: cfg.prefer, options: opts, cloud: plan(cfg.mode ?? o.mode))
              }
              let r = try await engine.transcribe(samples, mode: cfg.mode ?? o.mode, languages: cfg.prefer, options: opts, cloud: plan(cfg.mode ?? o.mode))
              let row = [url.lastPathComponent, String(format: "%.1f", Double(samples.count) / 16000), cfg.name,
                         r.lang.isEmpty ? "-" : r.lang, String(r.asrMs), String(r.llmMs), cell(r.text), cell(r.raw), cell(r.notes)]
              print(row.joined(separator: "\t"))
              fflush(stdout)
            } catch {
              FileHandle.standardError.write(Data("\(url.lastPathComponent): \(error.localizedDescription)\n".utf8))
              code = 1
            }
          }
        }
        for url in (o.cfgs.isEmpty ? files : []) {
          do {
            let samples = try RecordingStore.samples(from: url)
            if !warmed {
              warmed = true
              // warm every model up the way the first config will use it
              if let cfg = o.cfgs.first {
                var opts = cfg.options
                if let vf = cfg.vocabFile { opts.vocabulary = vf.map { words(from: $0) } ?? [] }
                Prompts.overrideDirectory = cfg.promptDir.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
                _ = try await engine.transcribe(samples, mode: cfg.mode ?? o.mode, languages: cfg.prefer, options: opts, cloud: plan(cfg.mode ?? o.mode))
                Prompts.overrideDirectory = nil
              } else {
                _ = try await engine.transcribe(samples, mode: o.mode, languages: [], cloud: plan(o.mode))
              }
            }
            for c in configs {
              let r = try await engine.transcribe(samples, mode: o.mode, languages: c, cloud: plan(o.mode))
              let row = [url.lastPathComponent, String(format: "%.1f", Double(samples.count) / 16000), label(c),
                         r.lang.isEmpty ? "-" : r.lang, String(r.asrMs), String(r.llmMs), cell(r.text)]
              print(row.joined(separator: "\t"))
              fflush(stdout)
            }
            for cfg in o.cfgs {
              var opts = cfg.options
              if let vf = cfg.vocabFile { opts.vocabulary = vf.map { words(from: $0) } ?? [] }
              Prompts.overrideDirectory = cfg.promptDir.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
              defer { Prompts.overrideDirectory = nil }
              let r = try await engine.transcribe(samples, mode: cfg.mode ?? o.mode, languages: cfg.prefer, options: opts, cloud: plan(cfg.mode ?? o.mode))
              let row = [url.lastPathComponent, String(format: "%.1f", Double(samples.count) / 16000), cfg.name,
                         r.lang.isEmpty ? "-" : r.lang, String(r.asrMs), String(r.llmMs), cell(r.text), cell(r.raw), cell(r.notes)]
              print(row.joined(separator: "\t"))
              fflush(stdout)
            }
          } catch {
            FileHandle.standardError.write(Data("\(url.lastPathComponent): \(error.localizedDescription)\n".utf8))
            code = 1
          }
        }
      } catch {
        FileHandle.standardError.write(Data("compare failed: \(error.localizedDescription)\n".utf8))
        code = 1
      }
      await engine.shutdown()   // release the models first, as --selftest does (llama.cpp / whisper.cpp assert otherwise)
      sem.signal()
    }
    sem.wait()
    fflush(stdout)
    return code
  }
}
