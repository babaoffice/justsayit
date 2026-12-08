import AppKit
import JSIEngine

// Hidden debug path: `JustSayIt --selftest file.wav [spoken|written|raw]` runs the WAV through the in-process
// SpeechEngine (VAD, language, ASR, cleanup), prints the JSON result to stdout and exits.
// JUSTSAYIT_SELFTEST_REPEAT=n runs the clip n times (n-1 warm-ups to stderr) and prints the last result,
// which is what a long-running app sees. JUSTSAYIT_SELFTEST_MODELS overrides the models folder.
let args = CommandLine.arguments
if let i = args.firstIndex(of: "--selftest") {
  guard i + 1 < args.count, let wav = FileManager.default.contents(atPath: args[i + 1]) else {
    FileHandle.standardError.write("usage: JustSayIt --selftest file.wav [mode]\n".data(using: .utf8)!)
    exit(2)
  }
  let mode = (i + 2 < args.count ? Mode(rawValue: args[i + 2]) : nil) ?? .spoken
  let repeats = max(1, Int(ProcessInfo.processInfo.environment["JUSTSAYIT_SELFTEST_REPEAT"] ?? "") ?? 1)
  let sem = DispatchSemaphore(value: 0)
  var code: Int32 = 0
  Task {
    do {
      let samples = try WAV.samples(from: wav)
      let files: SpeechEngine.Files
      if let m = ProcessInfo.processInfo.environment["JUSTSAYIT_SELFTEST_MODELS"] {
        files = SpeechEngine.Files(models: URL(fileURLWithPath: m))
      } else { files = SpeechEngine.Files() }
      let engine = SpeechEngine(files: files)
      await engine.start()
      try await engine.waitUntilReady(cleanup: mode != .raw)
      // JUSTSAYIT_SELFTEST_BEFORE=a.wav:b.wav runs other clips first (a different text, as in a real session).
      for path in (ProcessInfo.processInfo.environment["JUSTSAYIT_SELFTEST_BEFORE"] ?? "").split(separator: ":") {
        if let d = FileManager.default.contents(atPath: String(path)) {
          let o = try await engine.transcribe(try WAV.samples(from: d), mode: mode)
          FileHandle.standardError.write("before: \(o.lang) asr \(o.asrMs) ms, llm \(o.llmMs) ms\n".data(using: .utf8)!)
        }
      }
      var r = try await engine.transcribe(samples, mode: mode)
      for n in 1..<repeats {
        FileHandle.standardError.write("warm-up \(n): asr \(r.asrMs) ms, llm \(r.llmMs) ms\n".data(using: .utf8)!)
        r = try await engine.transcribe(samples, mode: mode)
      }
      let obj: [String: Any] = ["raw": r.raw, "text": r.text, "asr_ms": r.asrMs, "llm_ms": r.llmMs, "cleaned": r.cleaned, "lang": r.lang]
      let data = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])
      print(String(data: data, encoding: .utf8) ?? "")
    } catch {
      FileHandle.standardError.write("selftest failed: \(error.localizedDescription)\n".data(using: .utf8)!)
      code = 1
    }
    sem.signal()
  }
  sem.wait()
  // _exit, not exit: exit() runs llama.cpp's static destructors, and its Metal device asserts (abort, exit code 134)
  // when the cleanup model is still half loaded, as in raw mode. Nothing is left to flush.
  fflush(stdout)
  _exit(code)
}

MainActor.assumeIsolated {
  let app = NSApplication.shared
  let delegate = AppDelegate()
  app.delegate = delegate
  app.setActivationPolicy(.accessory)
  app.run()
}
