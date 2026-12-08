import Foundation
import JSICore
import JSIEngine

/// `JustSayIt --compare <dir-or-files…> [--prefer=yue,en]… [--mode=spoken|written|raw]`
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
  }

  static func parse(_ args: [String]) -> Options {
    var o = Options()
    guard let i = args.firstIndex(of: "--compare") else { return o }
    for a in args[(i + 1)...] {
      if a.hasPrefix("--prefer=") {
        let v = String(a.dropFirst("--prefer=".count))
        if v == "saved" { o.prefer.append(nil) }
        else { o.prefer.append(LanguagePreference.normalized(v.split(separator: ",").map(String.init))) }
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
    var configs: [[String]?] = [[]]   // Auto first
    configs += o.prefer
    var code: Int32 = 0
    let sem = DispatchSemaphore(value: 0)
    Task {
      let engine = SpeechEngine(files: SpeechEngine.Files())
      do {
        await engine.start()
        try await engine.waitUntilReady(cleanup: o.mode != .raw)
        print(["file", "seconds", "config", "lang", "asr_ms", "llm_ms", "text"].joined(separator: "\t"))
        var warmed = false
        for url in files {
          do {
            let samples = try RecordingStore.samples(from: url)
            if !warmed {
              warmed = true
              _ = try await engine.transcribe(samples, mode: o.mode, languages: [])
            }
            for c in configs {
              let r = try await engine.transcribe(samples, mode: o.mode, languages: c)
              let row = [url.lastPathComponent, String(format: "%.1f", Double(samples.count) / 16000), label(c),
                         r.lang.isEmpty ? "-" : r.lang, String(r.asrMs), String(r.llmMs), cell(r.text)]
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
