import CryptoKit
import Foundation
import JSICore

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

    // Recording style: tap to start / tap to finish
    func tapMachine() -> M { var m = M(); m.style = .tap; return m }
    var t = play([(.keyDown, 0), (.keyUp, 0.1)], from: tapMachine())
    check("tap mode: key down starts, the release does nothing, recording goes on", t.actions == [.startRecording] && t.machine.phase == .handsFree && t.machine.isRecording)
    t = play([(.keyDown, 0), (.keyUp, 0.1), (.keyDown, 6), (.keyUp, 6.1)], from: tapMachine())
    check("tap mode: the second tap finishes on key down (no waiting for the release)", t.actions == [.startRecording, .finish] && t.machine.phase == .analysing)
    t = play([(.keyDown, 0), (.keyUp, 2)], from: tapMachine())
    check("tap mode: a long first press is still just a start", t.actions == [.startRecording] && t.machine.isRecording)
    t = play([(.keyDown, 0), (.keyDown, 0.02), (.keyDown, 0.04), (.keyUp, 0.1)], from: tapMachine())
    check("tap mode: key repeat while held is ignored", t.actions == [.startRecording] && t.machine.phase == .handsFree)
    t = play([(.keyDown, 0), (.keyUp, 0.1), (.keyDown, 1), (.keyDown, 1.02), (.keyUp, 1.1), (.keyDown, 1.2)], from: tapMachine())
    check("tap mode: repeats after the finishing tap do not start anything", t.actions == [.startRecording, .finish])
    t = play([(.keyDown, 0), (.keyUp, 0.1), (.escape, 3)], from: tapMachine())
    check("tap mode: Esc cancels the recording", t.actions == [.startRecording, .cancelRecording] && t.machine.phase == .idle)
    t = play([(.keyDown, 0), (.keyUp, 0.1), (.otherKey, 1), (.otherKey, 2), (.keyDown, 5)], from: tapMachine())
    check("tap mode: typing while recording does not cancel", t.actions == [.startRecording, .finish])
    t = play([(.keyDown, 0), (.otherKey, 0.1)], from: tapMachine())
    check("tap mode: another key while still held in the first 0.3 s is a shortcut (quiet cancel)", t.actions == [.startRecording, .cancelQuietly] && t.machine.phase == .idle)
    t = play([(.keyDown, 0), (.otherKey, 0.8), (.keyDown, 4)], from: tapMachine())
    check("tap mode: another key after 0.3 s while held does not cancel (and the lost release does not matter)", t.actions == [.startRecording, .finish])
    t = play([(.keyDown, 0), (.keyUp, 0.1), (.limitReached, 300)], from: tapMachine())
    check("tap mode: the 5-minute cap still finishes", t.actions == [.startRecording, .finish])
    var h = M(); h.style = .hold
    t = play([(.keyDown, 0), (.keyUp, 0.1)], from: h)
    check("hold mode: a short tap is not hands-free, it finishes", t.actions == [.startRecording, .finish])
    t = play([(.keyDown, 0), (.keyUp, 2)], from: h)
    check("hold mode: release finishes", t.actions == [.startRecording, .finish])
    check("recording style: stored names, default is tap", RecordingStyle(rawValue: "both") == .both && RecordingStyle(rawValue: "x") == nil && RecordingStyle.default == .tap)
    check("hints follow the style", DictationKey.default.helpLine(style: .tap) == "Tap ⌥ to start, tap again to finish · Esc cancels"
          && DictationKey.default.helpLine(style: .hold) == "Hold ⌥ to talk · Esc cancels"
          && DictationKey.default.helpLine(style: .both) == DictationKey.default.helpLine)

    // Where a paste may go (pure part of Paster): password fields, Accessibility, no text box
    typealias F = PasteText.Focus
    func focus(_ role: String?, _ sub: String? = nil, settable: Bool = false, secure: Bool = false, app: String? = nil) -> F {
      PasteText.classifyFocus(role: role, subrole: sub, valueSettable: settable, secureEventInput: secure, frontBundleID: app)
    }
    check("secure field: subrole AXSecureTextField", focus("AXTextField", "AXSecureTextField") == .secure)
    check("secure field: unknown role + secure input on", focus(nil, secure: true) == .secure && focus("", secure: true) == .secure)
    check("a known role is not secure just because secure input is on", focus("AXTextField", secure: true) == .editable && focus("AXWebArea", secure: true) == .unknown)
    check("text roles and settable values are editable", focus("AXTextArea") == .editable && focus("AXSearchField") == .editable && focus("AXGroup", settable: true) == .editable)
    check("electron / web roles paste (unknown)", focus("AXWindow") == .unknown && focus("AXScrollArea") == .unknown && focus("AXWebArea") == .unknown
          && focus("AXApplication") == .unknown && focus("AXGroup") == .unknown && focus(nil) == .unknown)
    check("clearly non-text roles are blocked", ["AXButton", "AXStaticText", "AXImage", "AXMenuItem", "AXList", "AXTable", "AXCheckBox", "AXSlider"].allSatisfy { focus($0) == .notEditable })
    check("Finder / Dock with no focused element is blocked", focus(nil, app: "com.apple.finder") == .notEditable && focus(nil, app: "com.apple.dock") == .notEditable)
    check("decision: secure never pastes, even in a terminal or without Accessibility", PasteText.decide(focus: .secure, trusted: true, terminal: false) == .secure
          && PasteText.decide(focus: .secure, trusted: false, terminal: true) == .secure)
    check("decision: no Accessibility leaves the clipboard alone", PasteText.decide(focus: .editable, trusted: false, terminal: false) == .noAccessibility)
    check("decision: no text box, terminals excepted", PasteText.decide(focus: .notEditable, trusted: true, terminal: false) == .noTarget
          && PasteText.decide(focus: .notEditable, trusted: true, terminal: true) == .paste)
    check("decision: editable and unknown paste", PasteText.decide(focus: .editable, trusted: true, terminal: false) == .paste
          && PasteText.decide(focus: .unknown, trusted: true, terminal: false) == .paste)
    check("outcome has a secureField case that is not .pasted", Paster.Outcome.secureField != .pasted)
    check("restore delay: native 0.6 s, Electron / browsers / unknown 1.5 s",
          PasteText.restoreDelay(bundleID: "com.apple.TextEdit", frameworks: []) == 0.6
          && PasteText.restoreDelay(bundleID: "com.apple.Notes", frameworks: ["Foo.framework"]) == 0.6
          && PasteText.restoreDelay(bundleID: "com.hnc.Discord", frameworks: ["Electron Framework.framework", "Squirrel.framework"]) == 1.5
          && PasteText.restoreDelay(bundleID: "com.google.Chrome", frameworks: ["Google Chrome Framework.framework"]) == 1.5
          && PasteText.restoreDelay(bundleID: "org.mozilla.firefox", frameworks: []) == 1.5
          && PasteText.restoreDelay(bundleID: "x.y", frameworks: nil) == 1.5 && PasteText.restoreDelay(bundleID: nil, frameworks: []) == 1.5)
    check("terminal rule covers VS Code, Cursor, Zed", ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.todesktop.230313mzl4w4u92", "dev.zed.Zed", "dev.zed.Zed-Preview", "com.apple.Terminal"].allSatisfy { PasteText.isTerminal(bundleID: $0) }
          && !PasteText.isTerminal(bundleID: "com.apple.TextEdit") && !PasteText.isTerminal(bundleID: nil))
    check("terminal rule flattens line breaks", PasteText.forTarget("ls\nrm -rf x\n", terminal: true) == "ls rm -rf x" && PasteText.forTarget("a\nb", terminal: false) == "a\nb")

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

    // Cloud settings glue (a throwaway UserDefaults suite; local mode never reads the Keychain)
    let suite = "justsayit.selfcheck.\(UUID().uuidString)"
    let cfgDefaults = UserDefaults(suiteName: suite)!
    defer { cfgDefaults.removePersistentDomain(forName: suite) }
    let cfg = ModelConfig(defaults: cfgDefaults)
    check("cloud plan: local recognition + local cleanup sends nothing out", cfg.cloudPlan(for: .spoken) == nil && cfg.cloudPlan(for: .raw) == nil)
    check("server mode speech model defaults to whisper-1", cfg.serverSpeechModel == "whisper-1")
    cfg.setSpeechModel("my-whisper", for: .compatible)
    check("server mode speech model follows the compatible provider's speech model", cfg.serverSpeechModel == "my-whisper")
    cfg.setBaseURL("https://example.invalid/v1", for: .compatible)
    check("test connection without a model name or key fails before sending anything", {
      let sem = DispatchSemaphore(value: 0)
      nonisolated(unsafe) var ok = false
      Task {
        let r = await cfg.testConnection(.cleanup, endpoint: CloudEndpoint(baseURL: "https://example.invalid/v1", apiKey: nil, model: "m", label: "X"))
        if case .failure(let e) = r, (e as? CloudError) == .noKey("X") { ok = true }
        sem.signal()
      }
      sem.wait()
      return ok
    }())

    // Plans: saved settings from before the three plans carry over (throwaway suites)
    do {
      func fresh(_ old: String?) -> (ModelConfig, () -> Void) {
        let name = "justsayit.selfcheck.plan.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        if let old { d.set(old, forKey: ModelConfig.Key.mode) }
        return (ModelConfig(defaults: d), { d.removePersistentDomain(forName: name) })
      }
      let (none, c0) = fresh(nil); defer { c0() }
      check("plans: nothing saved = On this Mac", none.plan == .local && none.mode == .local)
      let (oldCloud, c1) = fresh("cloudAPI"); defer { c1() }
      check("plans: an old saved Cloud API becomes Your key with Cloud API", oldCloud.plan == .byok && oldCloud.byokMode == .cloudAPI && oldCloud.mode == .cloudAPI)
      let (oldServer, c2) = fresh("server"); defer { c2() }
      check("plans: an old saved Your server becomes Your key with Your server", oldServer.plan == .byok && oldServer.byokMode == .server && oldServer.mode == .server)
      let (oldLocal, c3) = fresh("local"); defer { c3() }
      check("plans: an old saved On this Mac stays", oldLocal.plan == .local)
      oldServer.plan = .local
      check("plans: choosing On this Mac after a migration sticks", oldServer.plan == .local && oldServer.mode == .local)
      oldServer.plan = .byok
      check("plans: going back to Your key remembers the Your server choice", oldServer.mode == .server)
      oldServer.byokMode = .cloudAPI
      oldServer.plan = .managed
      check("plans: JustSayIt Cloud is its own plan and keeps the Your key choice for later", oldServer.mode == .justsayitCloud && oldServer.byokMode == .cloudAPI)
      oldServer.mode = .server
      check("plans: setting the recognition mode to Your server selects Your key", oldServer.plan == .byok && oldServer.byokMode == .server)
    }

    // Paid unlock (throwaway suite and a throwaway key; the real licence key and settings are never touched)
    do {
      let signer = Curve25519.Signing.PrivateKey()
      func licence(_ json: String) -> String {
        let bytes = Data(json.utf8)
        return License.base64URLEncode(bytes) + "." + License.base64URLEncode(try! signer.signature(for: bytes))
      }
      let day = 86_400.0
      let nowSec = Int(Date().timeIntervalSince1970)
      let eSuite = "justsayit.selfcheck.ent.\(UUID().uuidString)"
      let eDefaults = UserDefaults(suiteName: eSuite)!
      defer { eDefaults.removePersistentDomain(forName: eSuite) }
      let locked = Entitlements(defaults: eDefaults, betaUnlock: false, publicKey: signer.publicKey)
      check("entitlements: nothing saved and no beta flag = locked", !locked.hasBYOK && locked.licenceState == .none)
      check("entitlements: beta unlock opens everything", Entitlements(defaults: eDefaults, betaUnlock: true, publicKey: signer.publicKey).hasBYOK)
      check("entitlements: garbage is refused and nothing is saved", {
        if case .failure = locked.setLicence("garbage") { return !locked.hasBYOK && locked.licenceText == nil }
        return false
      }())
      let good = licence(#"{"v":1,"id":"lic_t","entitlements":["byok"],"issued":1,"expires":\#(nowSec + 100 * 86_400),"customer":"cus_t","subscription":"sub_t"}"#)
      check("entitlements: a good licence unlocks", { if case .success = locked.setLicence(good) { return locked.hasBYOK && locked.licenceGrantsBYOK }; return false }())
      check("cloud plan: locked config returns nil even in Cloud API mode", {
        let lockedCfg = ModelConfig(defaults: cfgDefaults, entitlements: Entitlements(defaults: cfgDefaults, betaUnlock: false, publicKey: signer.publicKey))
        lockedCfg.mode = .cloudAPI
        lockedCfg.cleanup = .provider(.openai)
        defer { lockedCfg.mode = .local; lockedCfg.cleanup = .local }
        return lockedCfg.cloudPlan(for: .spoken) == nil && lockedCfg.cloudPlan(for: .raw) == nil
      }())
      let past = Entitlements(defaults: eDefaults, betaUnlock: false, publicKey: signer.publicKey, now: { Date().addingTimeInterval(200 * day) })
      check("entitlements: past its end the same licence is locked and shown as expired", !past.hasBYOK && { if case .expired = past.licenceState { return true }; return false }())
      locked.removeLicence()
      check("entitlements: Remove locks again", !locked.hasBYOK && locked.licenceText == nil)
      let old = licence(#"{"v":1,"id":"lic_o","entitlements":["byok"],"issued":1,"expires":\#(nowSec - 10)}"#)
      check("entitlements: an expired licence cannot be added", { if case .failure(.expired) = locked.setLicence(old) { return !locked.hasBYOK }; return false }())
      let forever = licence(#"{"v":1,"id":"lic_f","entitlements":["byok"],"issued":1}"#)
      _ = locked.setLicence(forever)
      check("entitlements: a licence without an end date does not expire", Entitlements(defaults: eDefaults, betaUnlock: false, publicKey: signer.publicKey, now: { Date().addingTimeInterval(9_000 * day) }).hasBYOK)
      let other = Entitlements(defaults: eDefaults, betaUnlock: false, publicKey: Curve25519.Signing.PrivateKey().publicKey)
      check("entitlements: a licence signed by another key is locked", !other.hasBYOK)

      // JustSayIt Cloud: needs a saved licence with "cloud"; the beta unlock and a BYOK-only licence are not enough
      let cSuite = "justsayit.selfcheck.cloud.\(UUID().uuidString)"
      let cDefaults = UserDefaults(suiteName: cSuite)!
      defer { cDefaults.removePersistentDomain(forName: cSuite) }
      let cEnt = Entitlements(defaults: cDefaults, betaUnlock: true, publicKey: signer.publicKey)
      let cCfg = ModelConfig(defaults: cDefaults, entitlements: cEnt)
      cCfg.mode = .justsayitCloud
      check("cloud mode: no licence (even in a beta build) sends nothing out", !cEnt.hasCloud && cCfg.cloudPlan(for: .spoken) == nil)
      _ = cEnt.setLicence(good)   // byok only
      check("cloud mode: a BYOK-only licence does not unlock JustSayIt Cloud", !cEnt.hasCloud && cCfg.cloudPlan(for: .spoken) == nil)
      let cloudLicence = licence(#"{"v":1,"id":"lic_c","entitlements":["cloud","byok"],"issued":1,"expires":\#(nowSec + 100 * 86_400),"customer":"cus_c","subscription":"sub_c"}"#)
      _ = cEnt.setLicence(cloudLicence)
      let plan = cCfg.cloudPlan(for: .spoken)
      check("cloud mode: a Cloud licence makes one request that does recognition and tidy-up", cEnt.hasCloud && plan?.dictate?.licence == License.normalise(cloudLicence) && plan?.speech == nil && plan?.cleanup == nil)
      check("cloud mode: raw mode uses the same single request", cCfg.cloudPlan(for: .raw)?.dictate != nil)
      check("cloud mode: the licence goes to the Worker over https", plan?.dictate?.baseURL.hasPrefix("https://") == true)
      cCfg.mode = .local
      check("cloud licence but On this Mac selected: nothing is sent out", cCfg.cloudPlan(for: .spoken) == nil)
      check("cloud licence: a new Cloud licence moves On this Mac to JustSayIt Cloud", cCfg.adoptCloud(after: cEnt.licence!) && cCfg.mode == .justsayitCloud)
      cCfg.mode = .cloudAPI
      check("cloud licence: Cloud API picked on purpose stays", !cCfg.adoptCloud(after: cEnt.licence!) && cCfg.mode == .cloudAPI)
      let cPast = Entitlements(defaults: cDefaults, betaUnlock: false, publicKey: signer.publicKey, now: { Date().addingTimeInterval(200 * day) })
      let cPastCfg = ModelConfig(defaults: cDefaults, entitlements: cPast)
      cPastCfg.mode = .justsayitCloud
      check("cloud mode: past the end of the licence dictation runs on this Mac", !cPast.hasCloud && cPastCfg.cloudPlan(for: .spoken) == nil)

      // Plan chip, Plan page buttons, menu line, Home nudge, trial flag (the plan UI's rules)
      let freeSuite = "justsayit.selfcheck.free.\(UUID().uuidString)"
      defer { UserDefaults(suiteName: freeSuite)?.removePersistentDomain(forName: freeSuite) }
      let free = Entitlements(defaults: UserDefaults(suiteName: freeSuite)!, betaUnlock: false, publicKey: signer.publicKey).planStatus
      check("plan: no licence is Free with an Upgrade action", free.isFree && free.label == "Free" && free.callToAction == "Upgrade" && free.menuLine == "Plan: Free · Upgrade…")
      check("plan: a Cloud licence is Cloud, nothing to buy", cEnt.planStatus.tier == .cloud && cEnt.planStatus.label == "Cloud" && !cEnt.planStatus.canUpgrade && cEnt.planStatus.menuLine == "Plan: Cloud")
      let ySuite = "justsayit.selfcheck.byok.\(UUID().uuidString)"
      defer { UserDefaults(suiteName: ySuite)?.removePersistentDomain(forName: ySuite) }
      let yEnt = Entitlements(defaults: UserDefaults(suiteName: ySuite)!, betaUnlock: false, publicKey: signer.publicKey)
      _ = yEnt.setLicence(good)
      check("plan: a Your key licence is Your key and can still go to Cloud", yEnt.planStatus.tier == .byok && yEnt.planStatus.canUpgrade && yEnt.planStatus.menuLine == "Plan: Your key · Upgrade…")
      check("plan: an ended licence shows Expired with Renew", cPast.planStatus.label == "Expired" && cPast.planStatus.callToAction == "Renew" && cPast.planStatus.expiredFrom == .cloud && !cPast.planStatus.isFree)
      let betaEnt = Entitlements(defaults: UserDefaults(suiteName: "justsayit.selfcheck.beta.\(UUID().uuidString)")!, betaUnlock: true, publicKey: signer.publicKey)
      check("plan: a beta build reads Beta, not Free, and gets no nudge", betaEnt.planStatus.label == "Beta" && !betaEnt.planStatus.isFree && betaEnt.planStatus.callToAction == nil)
      check("plan cards: Free user: Free is current, the others say Upgrade", PlanCardAction.of(.local, status: free, using: .local) == .current
            && PlanCardAction.of(.byok, status: free, using: .local) == .upgrade && PlanCardAction.of(.managed, status: free, using: .local) == .upgrade)
      check("plan cards: Cloud user: Cloud is current, Your key and Free say Switch", PlanCardAction.of(.managed, status: cEnt.planStatus, using: .managed) == .current
            && PlanCardAction.of(.byok, status: cEnt.planStatus, using: .managed) == .switchTo && PlanCardAction.of(.local, status: cEnt.planStatus, using: .managed) == .switchTo)
      check("plan cards: an ended Cloud licence says Renew on Cloud", PlanCardAction.of(.managed, status: cPast.planStatus, using: .local) == .renew
            && PlanCardAction.of(.local, status: cPast.planStatus, using: .local) == .current)
      let dismissed = Date(timeIntervalSince1970: 1_000_000)
      check("nudge: shows when never dismissed, hidden for 14 days after, back on day 15",
            !PlanCenter.nudgeHidden(dismissedAt: nil, now: dismissed)
            && PlanCenter.nudgeHidden(dismissedAt: dismissed, now: dismissed.addingTimeInterval(13.9 * day))
            && !PlanCenter.nudgeHidden(dismissedAt: dismissed, now: dismissed.addingTimeInterval(14.1 * day)))
      check("trial: the 7-day trial button is off unless the build turns it on", !PlanCopy.trialOffered)
      check("prices: Cloud US$60 / year or US$8.99 / month, Your key US$12 / year",
            PlanCopy.price(.managed, yearly: true) == "US$60 / year" && PlanCopy.price(.managed, yearly: false) == "US$8.99 / month" && PlanCopy.price(.byok, yearly: false) == "US$12 / year")
      check("prices: the buy links are the Worker's", PlanCopy.buyURL(.managed, yearly: true).absoluteString.hasSuffix("/buy/cloud?plan=yearly")
            && PlanCopy.buyURL(.managed, yearly: false).absoluteString.hasSuffix("/buy/cloud?plan=monthly") && PlanCopy.buyURL(.byok, yearly: true).path == "/buy/byok")
      check("plan copy: at most 6 words in a plan line, 5 in a benefit", Plan.allCases.allSatisfy { p in
        PlanCopy.line(p).split(separator: " ").count <= 6 && PlanCopy.benefits(p).count == 3 && PlanCopy.benefits(p).allSatisfy { $0.1.split(separator: " ").count <= 5 } })
    }

    // The news feed, the once-a-day fetch gate and the first-run tour (isolated defaults, nothing real is touched).
    for r in MainActor.assumeIsolated({ NewsChecks.run() }) {
      print("\(r.ok ? "PASS" : "FAIL")  \(r.name)")
      if !r.ok { failures += 1 }
    }

    // Crash and error reports: redaction, the log file, the report queue (isolated defaults, temporary files, a mocked server).
    let diagFails = MainActor.assumeIsolated { DiagChecks.run() }
    print("\(diagFails.isEmpty ? "PASS" : "FAIL")  crash and error reports (\(diagFails.count) problems)")
    for f in diagFails { print("FAIL  \(f)"); failures += 1 }

    print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
    return failures == 0 ? 0 : 1
  }
}
