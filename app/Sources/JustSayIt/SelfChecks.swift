import Foundation

/// `JustSayIt --selftest-ui`: scripted checks of the pure parts (state machine, level meter), no UI, no microphone.
/// Prints one line per check and exits 0 when all pass, 1 otherwise.
enum SelfChecks {
  static func run() -> Int32 {
    var failures = 0
    func check(_ name: String, _ ok: Bool) {
      print("\(ok ? "PASS" : "FAIL")  \(name)")
      if !ok { failures += 1 }
    }
    typealias M = DictationStateMachine
    /// Feeds (input, time) pairs and returns the actions in order.
    func play(_ steps: [(M.Input, Double)], from m: M = M()) -> (actions: [M.Action], machine: M) {
      var m = m
      var out: [M.Action] = []
      for (i, t) in steps { if let a = m.handle(i, at: t) { out.append(a) } }
      return (out, m)
    }

    var r = play([(.keyDown, 0), (.keyUp, 1.2)])
    check("hold 1.2 s then release confirms", r.actions == [.startRecording, .finish] && r.machine.phase == .analysing)

    r = play([(.keyDown, 0), (.keyUp, 0.3)])
    check("hold of exactly 0.3 s confirms", r.actions == [.startRecording, .finish])

    r = play([(.keyDown, 0), (.keyUp, 0.12)])
    check("tap (0.12 s) starts hands-free", r.actions == [.startRecording, .enterHandsFree] && r.machine.phase == .handsFree)

    r = play([(.keyDown, 0), (.keyUp, 0.1), (.keyDown, 5), (.keyUp, 5.08)])
    check("tap, tap confirms", r.actions == [.startRecording, .enterHandsFree, .finish] && r.machine.phase == .analysing)

    r = play([(.keyDown, 0), (.keyUp, 0.1), (.otherKey, 2), (.keyDown, 3), (.otherKey, 3.1), (.keyUp, 3.2)])
    check("other keys in hands-free do not cancel; ⌥+key on the second press is a shortcut and keeps recording",
          r.actions == [.startRecording, .enterHandsFree] && r.machine.phase == .handsFree)

    r = play([(.keyDown, 0), (.otherKey, 0.5), (.keyUp, 0.6)])
    check("⌥ with another key cancels quietly", r.actions == [.startRecording, .cancelQuietly] && r.machine.phase == .idle)

    r = play([(.keyDown, 0), (.escape, 0.5), (.keyUp, 0.6)])
    check("Esc while holding cancels with a message", r.actions == [.startRecording, .cancelRecording] && r.machine.phase == .idle)

    r = play([(.keyDown, 0), (.keyUp, 0.1), (.escape, 2)])
    check("Esc in hands-free cancels", r.actions == [.startRecording, .enterHandsFree, .cancelRecording])

    r = play([(.keyDown, 0), (.keyUp, 0.1), (.keyDown, 2), (.escape, 2.05)])
    check("Esc while the confirming tap is down cancels", r.actions.last == .cancelRecording && r.machine.phase == .idle)

    r = play([(.keyDown, 0), (.keyUp, 1), (.escape, 1.5)])
    check("Esc while analysing cancels the result", r.actions == [.startRecording, .finish, .cancelAnalysis] && r.machine.phase == .idle)

    r = play([(.escape, 0), (.keyUp, 1), (.otherKey, 2)])
    check("Esc, release and other keys do nothing while idle", r.actions.isEmpty && r.machine.phase == .idle)

    r = play([(.keyDown, 0), (.keyUp, 1), (.keyDown, 2), (.keyUp, 2.2)])
    check("⌥ is ignored while analysing", r.actions == [.startRecording, .finish] && r.machine.phase == .analysing)

    r = play([(.keyDown, 0), (.keyUp, 0.1), (.limitReached, 300)])
    check("5-minute cap in hands-free finishes", r.actions == [.startRecording, .enterHandsFree, .finish])

    var m = M()
    _ = m.handle(.keyDown, at: 0); _ = m.handle(.keyUp, at: 2); m.reset()
    check("reset (result arrived) returns to idle and a new press starts", m.handle(.keyDown, at: 3) == .startRecording)

    // Custom combination (⌃⌥Space) and the other single keys: the machine does not care which key it is.
    r = play([(.keyDown, 0), (.keyUp, 0.8)])
    check("custom combo: hold then release confirms", r.actions == [.startRecording, .finish])
    r = play([(.keyDown, 0), (.keyUp, 0.15), (.keyDown, 4), (.keyUp, 4.1)])
    check("custom combo: tap, tap confirms", r.actions == [.startRecording, .enterHandsFree, .finish])
    r = play([(.keyDown, 0), (.keyUp, 0.15), (.escape, 3)])
    check("custom combo: Esc cancels", r.actions == [.startRecording, .enterHandsFree, .cancelRecording])
    r = play([(.keyDown, 0), (.keyUp, 0.9), (.escape, 1.4), (.keyDown, 2), (.keyUp, 2.8)])
    check("a new dictation works after Esc cancelled the analysis", r.actions == [.startRecording, .finish, .cancelAnalysis, .startRecording, .finish])

    // Dictation key: storage, hints, validation
    let combo = DictationKey.custom(keyCode: 49, mods: [.control, .option])
    check("custom key reads ⌃⌥Space", combo.symbol == "⌃⌥Space" && combo.helpLine == "Hold or tap ⌃⌥Space · Esc cancels")
    check("single key hints", DictationKey.default.helpLine == "Hold ⌥ or tap ⌥ · Esc cancels"
          && DictationKey.modifier(.rightCommand).finishHint(handsFree: true) == "Tap ⌘ to finish · Esc to cancel"
          && DictationKey.modifier(.fn).finishHint(handsFree: false) == "Release fn to finish · Esc to cancel")
    check("keys survive saving", ModifierKey.allCases.allSatisfy { DictationKey(storage: DictationKey.modifier($0).storage) == .modifier($0) }
          && DictationKey(storage: combo.storage) == combo && DictationKey(storage: "junk") == nil)
    check("key codes", ModifierKey.allCases.map(\.keyCode) == [61, 58, 54, 62, 60, 63])
    check("⌥D and ⌃⌥Space are allowed", DictationKey.validateCustom(keyCode: 2, mods: [.option]) == nil
          && DictationKey.validateCustom(keyCode: 49, mods: [.control, .option]) == nil)
    check("a key without a modifier is refused", DictationKey.validateCustom(keyCode: 2, mods: []) != nil
          && DictationKey.validateCustom(keyCode: 2, mods: [.shift]) != nil)
    let reserved: [(UInt16, String)] = [(12, "Q"), (13, "W"), (8, "C"), (9, "V"), (7, "X"), (6, "Z"), (49, "Space"), (48, "Tab")]
    check("⌘Q ⌘W ⌘C ⌘V ⌘X ⌘Z ⌘Space ⌘Tab are refused",
          reserved.allSatisfy { DictationKey.validateCustom(keyCode: $0.0, mods: [.command]) == "⌘\($0.1) is used by macOS and most apps. Pick another combination." })
    check("⌘⌥Space is fine, Esc is not", DictationKey.validateCustom(keyCode: 49, mods: [.command, .option]) == nil
          && DictationKey.validateCustom(keyCode: 53, mods: [.control]) != nil)
    check("Carbon modifier bits", ShortcutMods([.control, .option, .shift, .command]).carbon == 4096 + 2048 + 512 + 256)

    // Word count for the stats
    check("words: CJK characters count one each, Latin words one each",
          WordCount.count("你好世界") == 4 && WordCount.count("Hello, don't stop") == 3 && WordCount.count("今日 meeting 三點") == 5
          && WordCount.count("") == 0)

    // Level meter
    check("silence is exactly 0", LevelMeter.level(rms: 0, peak: 0) == 0 && LevelMeter.level(rms: 0.0008, peak: 0.002) == 0)
    check("room noise (-56 dB) is 0", LevelMeter.norm(0.0016) == 0)
    let speech = LevelMeter.level(rms: 0.06, peak: 0.25)      // about -24 dB
    let loud = LevelMeter.level(rms: 0.25, peak: 0.8)         // about -12 dB
    check("normal speech is mid-height", speech > 0.4 && speech < 0.85)
    check("loud speech is nearly full", loud > 0.95 && loud <= 1)
    var sine = [Float](repeating: 0, count: 320)
    for i in 0..<320 { sine[i] = 0.1 * sin(Float(i) * 0.3) }
    let meas = sine.withUnsafeBufferPointer { LevelMeter.measure($0.baseAddress!, count: 320) }
    check("measure: RMS of a 0.1 sine is 0.0707, peak 0.1", abs(meas.rms - 0.0707) < 0.004 && abs(meas.peak - 0.1) < 0.002)

    var s = LevelSmoother()
    let up = (0..<3).map { _ in s.step(0.9) }
    check("smoother attacks fast (>0.7 within 3 ticks)", up.last! > 0.7)
    let down = (0..<30).map { _ in s.step(0) }
    check("smoother decays slowly, then settles on 0", down[0] > 0.5 && down.last! == 0)

    var trace = LevelTrace(count: 24)
    check("trace starts flat with 24 bars", trace.bars.count == 24 && trace.bars.allSatisfy { $0 == 0 })
    for _ in 0..<10 { trace.push(0.8) }
    for _ in 0..<10 { trace.push(0) }
    let loudBars = trace.bars.filter { $0 > 0.5 }.count
    check("trace scrolls: loud bars move left, newest on the right is flat", loudBars == 5 && trace.bars.last == 0 && trace.bars.count == 24)

    print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
    return failures == 0 ? 0 : 1
  }
}
