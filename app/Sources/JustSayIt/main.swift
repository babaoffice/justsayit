import AppKit
import JSIEngine

// Hidden debug path: `JustSayIt --selftest file.wav [spoken|written|raw]` runs the WAV through the in-process
// SpeechEngine (VAD, language, ASR, cleanup), prints the JSON result to stdout and exits.
// JUSTSAYIT_SELFTEST_REPEAT=n runs the clip n times (n-1 warm-ups to stderr) and prints the last result,
// which is what a long-running app sees. JUSTSAYIT_SELFTEST_MODELS overrides the models folder.
// Everything stays on this Mac unless `--cloud` is added: then the Models page settings (provider, key) are used and the audio is uploaded.
let args = CommandLine.arguments
// `--preview-window [page] [light|dark] [--snap=DIR]` / `--preview-window --check-stores`: the main window with made-up data.
if args.contains("--preview-window") || args.contains("--check-stores") { MainActor.assumeIsolated { MainWindowPreview.run(args: args) } }
// `--compare <dir-or-files…> [--prefer=yue,en]… [--mode=spoken]`: Auto vs preferred languages on saved audio, as a table (Compare.swift).
if args.contains("--compare") { exit(Compare.run(args: args)) }
// `--selftest-ui`: scripted checks of the dictation state machine and the level meter (no UI, no microphone).
if args.contains("--selftest-ui") { exit(SelfChecks.run()) }
if let i = args.firstIndex(of: "--selftest") {
  guard i + 1 < args.count, let wav = FileManager.default.contents(atPath: args[i + 1]) else {
    FileHandle.standardError.write("usage: JustSayIt --selftest file.wav [mode]\n".data(using: .utf8)!)
    exit(2)
  }
  let mode = (i + 2 < args.count ? Mode(rawValue: args[i + 2]) : nil) ?? .spoken
  let useCloud = args.contains("--cloud")
  if useCloud { FileHandle.standardError.write("--cloud: the audio is sent to the provider or server chosen on the Plan page\n".data(using: .utf8)!) }
  let repeats = max(1, Int(ProcessInfo.processInfo.environment["JUSTSAYIT_SELFTEST_REPEAT"] ?? "") ?? 1)
  let sem = DispatchSemaphore(value: 0)
  var code: Int32 = 0
  Task {
    var engineToStop: SpeechEngine?
    do {
      let samples = try WAV.samples(from: wav)
      let files: SpeechEngine.Files
      if let m = ProcessInfo.processInfo.environment["JUSTSAYIT_SELFTEST_MODELS"] {
        files = SpeechEngine.Files(models: URL(fileURLWithPath: m))
      } else { files = SpeechEngine.Files() }
      let engine = SpeechEngine(files: files)
      engineToStop = engine
      await engine.start()
      try await engine.waitUntilReady(cleanup: mode != .raw)
      // JUSTSAYIT_SELFTEST_BEFORE=a.wav:b.wav runs other clips first (a different text, as in a real session).
      for path in (ProcessInfo.processInfo.environment["JUSTSAYIT_SELFTEST_BEFORE"] ?? "").split(separator: ":") {
        if let d = FileManager.default.contents(atPath: String(path)) {
          let o = try await engine.transcribe(try WAV.samples(from: d), mode: mode, cloud: useCloud ? ModelConfig.shared.cloudPlan(for: mode) : nil)
          FileHandle.standardError.write("before: \(o.lang) asr \(o.asrMs) ms, llm \(o.llmMs) ms\n".data(using: .utf8)!)
        }
      }
      var r = try await engine.transcribe(samples, mode: mode, cloud: useCloud ? ModelConfig.shared.cloudPlan(for: mode) : nil)
      for n in 1..<repeats {
        FileHandle.standardError.write("warm-up \(n): asr \(r.asrMs) ms, llm \(r.llmMs) ms\n".data(using: .utf8)!)
        r = try await engine.transcribe(samples, mode: mode, cloud: useCloud ? ModelConfig.shared.cloudPlan(for: mode) : nil)
      }
      let obj: [String: Any] = ["raw": r.raw, "text": r.text, "asr_ms": r.asrMs, "llm_ms": r.llmMs, "cleaned": r.cleaned, "lang": r.lang]
      let data = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])
      print(String(data: data, encoding: .utf8) ?? "")
    } catch {
      FileHandle.standardError.write("selftest failed: \(error.localizedDescription)\n".data(using: .utf8)!)
      code = 1
    }
    // Release the models first: exit() runs llama.cpp's and whisper.cpp's static destructors, and their Metal
    // devices assert (abort, exit code 134) while a model is alive or half loaded, as in raw mode.
    await engineToStop?.shutdown()
    sem.signal()
  }
  sem.wait()
  fflush(stdout)
  exit(code)
}

// launchd started this copy (Run in background) while one already runs: bring that one forward and leave (BackgroundAgent).
if BackgroundAgent.isAnotherCopyRunning() { exit(0) }

MainActor.assumeIsolated {
  let app = NSApplication.shared
  let delegate = AppDelegate()
  app.delegate = delegate
  app.setActivationPolicy(.accessory)
  app.run()
}
