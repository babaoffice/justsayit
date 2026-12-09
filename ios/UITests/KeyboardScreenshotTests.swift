import XCTest

/// Drives the real JustSayIt keyboard in the simulator: puts the cursor in the "Try it" field of Settings, switches to the
/// JustSayIt keyboard with the globe key, types, and saves screenshots to /tmp/jsi-shots (portrait, dark, landscape).
/// The keyboard must be added once: tools/simulator-add-keyboard.sh (it writes the simulator's keyboard list).
final class KeyboardScreenshotTests: XCTestCase {
  let out = "/tmp/jsi-shots"

  override func setUp() {
    continueAfterFailure = false
    try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
  }

  private func shot(_ name: String) {
    let png = XCUIScreen.main.screenshot().pngRepresentation
    try? png.write(to: URL(fileURLWithPath: "\(out)/\(name).png"))
  }

  /// The keys live in the keyboard's own process, so they are not in the app's accessibility tree: tap by position, using
  /// the same geometry as KeyboardViewController.layoutKeys (portrait).
  private func tapKey(_ app: XCUIApplication, _ c: String) {
    // The system gives our keyboard 226 pt (it shrinks the rows to fit); below it is the 73 pt globe / dictation strip.
    let win = app.windows.firstMatch.frame
    let kb = CGRect(x: 0, y: win.height - 226 - 73, width: win.width, height: 226)
    let W = kb.width, m: CGFloat = 3, gap: CGFloat = 6
    let w = (W - 2 * m - 9 * gap) / 10
    let vgap: CGFloat = 11, top = kb.minY + 46 + 8, rowH = (kb.height - 46 - 8 - 4 - 3 * vgap) / 4  // 226 pt in total
    func y(_ r: Int) -> CGFloat { top + CGFloat(r) * (rowH + vgap) + rowH / 2 }
    let rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
    var point: CGPoint?
    for (r, row) in rows.enumerated() {
      guard c.count == 1, let i = row.firstIndex(of: Character(c)) else { continue }
      let idx = CGFloat(row.distance(from: row.startIndex, to: i))
      let n = CGFloat(row.count)
      let x0: CGFloat
      if r == 2 { x0 = m + (W - 2 * m - 7 * w - 8 * gap) / 2 + gap } else { x0 = (W - (n * w + (n - 1) * gap)) / 2 }
      point = CGPoint(x: x0 + idx * (w + gap) + w / 2, y: y(r))
    }
    if c == "123" { point = CGPoint(x: m + w * 1.3 / 2, y: y(3)) }
    if c == "space" { point = CGPoint(x: W / 2, y: y(3)) }
    guard let p = point else { return }
    let origin = app.coordinate(withNormalizedOffset: .zero)
    origin.withOffset(CGVector(dx: p.x, dy: p.y)).tap()
    Thread.sleep(forTimeInterval: 0.12)
  }

  private func launchWithJustSayItKeyboard(_ app: XCUIApplication, dark: Bool = false, extra: [String] = []) {
    app.launchArguments = ["-onboarded", "YES", "-JSIDebugScreen", "settings"] + (dark ? ["-JSIDark", "YES"] : []) + extra
    app.launch()
    let field = app.textFields["tryField"]
    var tries = 0
    while !field.isHittable && tries < 8 { app.swipeUp(); tries += 1 }
    field.tap()
    // Cycle the globe key until the JustSayIt keyboard (it has the "Dictate" mic button) is up.
    for _ in 0..<5 {
      if ["Open JustSayIt to start dictation", "Dictate with JustSayIt", "Stop JustSayIt dictation"].contains(where: { app.buttons[$0].exists }) { return }
      let globe = app.buttons["Next keyboard"]
      if globe.waitForExistence(timeout: 2) { globe.tap() }
      Thread.sleep(forTimeInterval: 0.6)
    }
    XCTFail("JustSayIt keyboard did not appear. Add it first (tools/simulator-add-keyboard.sh).")
  }

  /// Light mode: start (shift on), typing with suggestions and autocorrect, the number page.
  func testPortraitTyping() {
    let app = XCUIApplication()
    XCUIDevice.shared.orientation = .portrait
    launchWithJustSayItKeyboard(app)
    Thread.sleep(forTimeInterval: 0.8)
    shot("kb-1-start")                 // shift is on at the start of a field
    for k in ["h", "e", "l", "o", "space", "w", "o", "r", "l", "d", "s"] { tapKey(app, k) }
    shot("kb-2-typing")                // suggestion strip; "helo" was autocorrected to "Help"
    tapKey(app, "123")
    Thread.sleep(forTimeInterval: 0.4)
    shot("kb-3-numbers")
  }

  /// The app is forced to dark (-JSIDark); the keyboard follows its host.
  func testDarkPortrait() {
    let app = XCUIApplication()
    XCUIDevice.shared.orientation = .portrait
    launchWithJustSayItKeyboard(app, dark: true)
    for k in ["h", "i", "space", "t", "h", "e", "r"] { tapKey(app, k) }
    Thread.sleep(forTimeInterval: 0.5)
    shot("kb-4-dark")
  }

  func testLandscape() {
    let app = XCUIApplication()
    XCUIDevice.shared.orientation = .landscapeLeft
    launchWithJustSayItKeyboard(app)
    Thread.sleep(forTimeInterval: 1.0)
    shot("kb-5-landscape")
    XCUIDevice.shared.orientation = .portrait
  }

  /// With a live session (the app already holds the microphone) the keyboard's mic starts and stops recording, and the
  /// result is typed into the field. `tools/dictation-demo.sh` plays a sample WAV through the Mac's speakers meanwhile.
  func testDictationFromKeyboard() {
    let app = XCUIApplication()
    XCUIDevice.shared.orientation = .portrait
    launchWithJustSayItKeyboard(app, extra: ["-recognitionMode", "onDevice", "-JSIDebugSession", "YES"])
    Thread.sleep(forTimeInterval: 2.5)         // the session sends its first heartbeat
    let win = app.windows.firstMatch.frame
    let mic = app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: win.width - 37, dy: win.height - 226 - 73 + 23))
    mic.tap()
    try? "started".write(toFile: "\(out)/mic-started", atomically: true, encoding: .utf8)
    Thread.sleep(forTimeInterval: 4)
    shot("kb-6-recording")
    Thread.sleep(forTimeInterval: 6)
    mic.tap()                                  // stop: the app transcribes and the keyboard types the text
    Thread.sleep(forTimeInterval: 1.0)
    shot("kb-7-transcribing")
    Thread.sleep(forTimeInterval: 4)
    shot("kb-8-inserted")
  }
}
