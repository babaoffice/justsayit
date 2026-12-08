import AppKit
import SwiftUI

/// `JustSayIt --preview-ui [--preview-state=NAME] [--preview-appearance=dark|light] [--preview-step=SECONDS]`
///
/// Shows every overlay state in turn with a synthetic (but speech-like) level signal, the result card with sample
/// Cantonese + English text, then the dictation key settings, about 3 s each, so the look can be checked and screenshotted
/// without a microphone. It starts no hotkey, no engine and no recorder, asks for no permission and writes no file.
/// With `--preview-state=NAME` one state stays on screen until the process is killed; the line
/// `FRAME x y w h` (screen coordinates, top-left origin, for `screencapture -R`) is printed to stdout.
/// Names: recording silence handsfree analysing success nospeech cancelled error card cardlong cardexpanded cardsticky cardstickylong cardbottom hotkeys. The main window has its own preview: `--preview-window [home|history|dictionary|settings] [light|dark] [--snap=DIR]`.
struct PreviewOptions {
  var state: String?
  var appearance: NSAppearance?
  var step: TimeInterval = 3
  /// Folder for PNG snapshots rendered by the app itself (no Screen Recording permission needed).
  var snapDir: String?
  var dark: Bool { appearance?.name == .darkAqua }

  static func parse(_ args: [String]) -> PreviewOptions? {
    guard args.contains("--preview-ui") else { return nil }
    var o = PreviewOptions()
    for a in args {
      if a.hasPrefix("--preview-state=") { o.state = String(a.dropFirst("--preview-state=".count)) }
      if a.hasPrefix("--preview-step="), let v = Double(a.dropFirst("--preview-step=".count)) { o.step = v }
      if a.hasPrefix("--preview-snap=") { o.snapDir = String(a.dropFirst("--preview-snap=".count)) }
      if a == "--preview-appearance=dark" { o.appearance = NSAppearance(named: .darkAqua) }
      if a == "--preview-appearance=light" { o.appearance = NSAppearance(named: .aqua) }
    }
    return o
  }
}

/// A made-up microphone level that moves like speech: syllables of changing loudness, short gaps between words.
/// Only the preview uses it; the app itself only ever shows `Recorder`'s measurements.
enum SyntheticSpeech {
  static func level(at t: Double) -> Float {
    let syllable = 0.17
    let index = Int(t / syllable)
    let phase = Float((t / syllable).truncatingRemainder(dividingBy: 1))
    func hash(_ n: Int) -> Float {
      var x = UInt32(truncatingIfNeeded: n &* 2_654_435_761)
      x ^= x >> 15; x = x &* 2_246_822_519; x ^= x >> 13
      return Float(x % 1000) / 1000
    }
    if hash(index / 5 + 91) < 0.18 && index % 5 < 2 { return 0.02 * hash(index) }   // a pause between phrases
    let amp = 0.35 + 0.65 * hash(index)
    let env = pow(sin(Float.pi * phase), 0.8)
    return min(1, amp * env + 0.03 * hash(index &* 7 + Int(phase * 10)))
  }
}

@MainActor
final class PreviewRunner {
  private let options: PreviewOptions
  private let overlay: Overlay
  private let card: ResultCard
  private var hotkeyWindow: NSWindow?
  private let hotkeySettings = HotkeySettings(persist: false)
  private var timer: Timer?
  private var clock = 0.0
  private var speaking = false
  private var speechStart = 0.0

  static let sampleCard = "各位同事早晨，今日 meeting 會喺三點喺 Central 開，記得帶埋 Claude Code 嘅 demo。The launch is next Friday, and ChatDaddy 會先 roll out 俾 beta users。"

  init(options: PreviewOptions, overlay: Overlay, card: ResultCard) {
    self.options = options
    self.overlay = overlay
    self.card = card
  }

  func start() {
    // The 30 Hz tick: feeds the synthetic level through the same overlay path the real recorder uses.
    timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
    RunLoop.main.add(timer!, forMode: .common)

    if let name = options.state {
      show(name)
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in printFrame(for: name) }
      return
    }
    let steps: [(String, Double)] = [
      ("recording", options.step + 1), ("handsfree", options.step), ("analysing", options.step), ("success", 2),
      ("nospeech", 2.4), ("cancelled", 2), ("card", options.step + 1), ("cardlong", options.step), ("cardexpanded", options.step), ("cardsticky", options.step), ("cardbottom", options.step),
      ("hotkeys", options.step),
    ]
    var at = 0.4
    for (name, len) in steps {
      DispatchQueue.main.asyncAfter(deadline: .now() + at) { [self] in show(name, length: len); printFrame(for: name) }
      at += len
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + at) { _exit(0) }
  }

  private var elapsedBase = 0
  private func tick() {
    clock += 1.0 / 30.0
    guard speaking else { return }
    let t = clock - speechStart
    overlay.push(level: t < 0.7 && options.state == nil ? 0 : SyntheticSpeech.level(at: t), elapsed: elapsedBase + Int(t))
  }

  /// `length` = how long the step stays on screen (nil: until the process is killed). The snapshot is taken once the
  /// state's own view has rendered, and always before its own timer (auto-hide, the next step) ends it.
  private func show(_ name: String, length: Double? = nil) {
    if options.snapDir != nil {
      let hidesAfter: [String: Double] = ["success": 0.9, "nospeech": 1.8, "cancelled": 1.0, "error": 3.5]
      var at = 2.4
      if let h = hidesAfter[name] { at = min(at, h - 0.25) }
      if let length { at = min(at, length - 0.25) }
      DispatchQueue.main.asyncAfter(deadline: .now() + max(0.4, at)) { [self] in snapshot(name) }
    }
    card.hide()
    switch name {
    case "recording", "silence", "handsfree":
      overlay.showRecording()
      elapsedBase = 6
      speaking = true
      speechStart = clock
      if name == "silence" { speaking = false; overlay.push(level: 0, elapsed: 7) }
      if name == "handsfree" { overlay.setHandsFree() }
    case "analysing":
      overlay.showRecording()
      elapsedBase = 6
      speaking = true
      speechStart = clock
      // Switches to "analysing" at 1.8 s, or earlier in a short step so its own snapshot still sees it.
      let switchAt = min(1.8, (length ?? 3.6) * 0.5)
      DispatchQueue.main.asyncAfter(deadline: .now() + switchAt) { [self] in speaking = false; overlay.showAnalysing() }
    case "success": speaking = false; overlay.showSuccess()
    case "nospeech": speaking = false; overlay.showNotice("No speech heard")
    case "cancelled": speaking = false; overlay.showCancelled()
    case "error": speaking = false; overlay.showError("Copied – allow Accessibility to auto-paste")
    case "card": speaking = false; overlay.hide(); card.show(text: Self.sampleCard, lang: "yue", mode: "spoken", kind: .pasted)
    case "cardlong", "cardexpanded":
      speaking = false; overlay.hide()
      card.show(text: Self.longText, lang: "yue", mode: "written", kind: .pasted)
      // One run-loop turn after the card is on screen (toggling inside `show` laid out an empty card).
      if name == "cardexpanded" { DispatchQueue.main.async { [self] in card.toggleExpanded() } }
    case "cardsticky", "cardstickylong":
      speaking = false; overlay.hide()
      card.show(text: name == "cardsticky" ? Self.sampleCard : Self.longText, lang: "yue", mode: "spoken",
                kind: .notPasted(reason: "No text box is selected"))
    case "cardbottom":
      speaking = false; overlay.hide(); ResultCard.positionOverride = "bottom"
      card.show(text: Self.sampleCard, lang: "yue", mode: "spoken", kind: .pasted)
    case "hotkeys":
      speaking = false; overlay.hide(); showHotkeyWindow()
    default: break
    }
  }

  static let longText = "各位同事早晨，今日 meeting 會喺三點喺 Central 開，記得帶埋 Claude Code 嘅 demo。第一部分係 launch plan：The launch is next Friday, and ChatDaddy 會先 roll out 俾 beta users，之後再逐步開放。第二部分係 pricing，我哋決定保留現有 plan，但係會加一個新嘅 Team tier，每個 seat 每月 HK$98。第三部分係 support：WhatsApp 同 email 嘅回覆時間要壓到十五分鐘之內。最後，請大家今個星期五之前將自己負責嗰部分嘅 checklist 更新晒，有問題隨時 ping 我，多謝。"

  private func showHotkeyWindow() {
    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 560), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    w.title = "Settings (preview)"
    w.isReleasedWhenClosed = false
    w.contentViewController = NSHostingController(rootView: HotkeySettingsView(settings: hotkeySettings)
      .padding(24).frame(width: 480).background(Color(nsColor: .windowBackgroundColor)))
    w.center()
    hotkeyWindow = w
    NSApp.activate(ignoringOtherApps: true)
    w.makeKeyAndOrderFront(nil)
  }

  private func printFrame(for name: String) {
    let rect: NSRect?
    switch name {
    case _ where name.hasPrefix("card"): rect = card.frame
    case "hotkeys": rect = hotkeyWindow?.frame
    default: rect = overlay.frame
    }
    guard var r = rect, let screen = NSScreen.screens.first else { return }
    if !(name == "hotkeys" || name.hasPrefix("card")) {   // the pill: add room for its shadow
      r = r.insetBy(dx: -30, dy: -30)
    }
    let top = screen.frame.height - r.maxY
    print("FRAME \(Int(r.minX)) \(Int(top)) \(Int(r.width)) \(Int(r.height)) \(name)")
    fflush(stdout)
  }

  /// Renders the view into a PNG on a plain backdrop (the real blur material is drawn by the window server, so a
  /// self-rendered image shows a flat stand-in for it; layout, colours and animation state are real).
  private func snapshot(_ name: String) {
    guard let dir = options.snapDir else { return }
    let view: NSView?
    let isWindow = name == "hotkeys"
    switch name {
    case _ where name.hasPrefix("card"): view = card.snapshotView
    case "hotkeys": view = hotkeyWindow?.contentView
    default: view = overlay.snapshotView
    }
    guard let view, view.bounds.width > 0, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: rep)
    let dark = options.dark
    let margin: CGFloat = isWindow ? 0 : 40
    let size = NSSize(width: view.bounds.width + margin * 2, height: view.bounds.height + margin * 2)
    let img = NSImage(size: size)
    img.lockFocus()
    NSColor(calibratedRed: dark ? 0.22 : 0.62, green: dark ? 0.26 : 0.70, blue: dark ? 0.34 : 0.82, alpha: 1).setFill()
    NSRect(origin: .zero, size: size).fill()
    let r = NSRect(x: margin, y: margin, width: view.bounds.width, height: view.bounds.height)
    if !isWindow {
      let radius: CGFloat = name.hasPrefix("card") ? 16 : 20
      let path = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
      NSGraphicsContext.saveGraphicsState()
      path.addClip()
      (dark ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.94, alpha: 1)).setFill()   // stand-in for the HUD material
      r.fill()
      rep.draw(in: r)
      NSGraphicsContext.restoreGraphicsState()
      NSColor.separatorColor.setStroke()
      path.lineWidth = 0.5
      path.stroke()
    } else {
      rep.draw(in: r)
    }
    img.unlockFocus()
    guard let tiff = img.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
    let file = "\(dir)/\(dark ? "dark" : "light")-\(name).png"
    try? png.write(to: URL(fileURLWithPath: file))
    print("SNAP \(file)")
    fflush(stdout)
  }
}
