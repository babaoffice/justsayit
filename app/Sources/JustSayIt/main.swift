import AppKit

// Hidden debug path: `JustSayIt --selftest file.wav [spoken|written|raw]` posts the WAV to the engine,
// prints the JSON result to stdout and exits.
let args = CommandLine.arguments
if let i = args.firstIndex(of: "--selftest") {
  guard i + 1 < args.count, let wav = FileManager.default.contents(atPath: args[i + 1]) else {
    FileHandle.standardError.write("usage: JustSayIt --selftest file.wav [mode]\n".data(using: .utf8)!)
    exit(2)
  }
  let mode = (i + 2 < args.count ? EngineManager.Mode(rawValue: args[i + 2]) : nil) ?? .spoken
  let sem = DispatchSemaphore(value: 0)
  var code: Int32 = 0
  Task {
    do {
      let r = try await EngineManager.transcribe(wav: wav, mode: mode)
      let obj: [String: Any] = ["raw": r.raw, "text": r.text, "asr_ms": r.asr_ms ?? 0, "llm_ms": r.llm_ms ?? 0, "cleaned": r.cleaned ?? false, "lang": r.lang ?? ""]
      let data = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])
      print(String(data: data, encoding: .utf8) ?? "")
    } catch {
      FileHandle.standardError.write("selftest failed: \(error.localizedDescription)\n".data(using: .utf8)!)
      code = 1
    }
    sem.signal()
  }
  sem.wait()
  exit(code)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
