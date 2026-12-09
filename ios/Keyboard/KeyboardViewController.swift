import UIKit

/// JustSayIt Keyboard: a full English QWERTY keyboard with a mic button for JustSayIt dictation.
///
/// Dictation uses the app's "session" (see AppModel.swift): the first mic tap opens the app by URL, which opens the
/// microphone and keeps it open in the background. While that session is live, the mic button here only sends a
/// Darwin notification (start / stop); the app records, recognises, writes the result to the App Group, and this
/// keyboard inserts it with `textDocumentProxy.insertText`. The keyboard itself never touches the microphone or the
/// network. Chinese typing is not here: the globe key switches to the system Chinese keyboards.
final class KeyboardViewController: UIInputViewController {
  private enum Page { case letters, numbers, symbols }
  private enum Shift { case off, once, caps }

  // MARK: state
  private let root = KeyboardRootView()
  private var page = Page.letters
  private var shift = Shift.once { didSet { updateKeyTitles() } }
  private var autoShifted = true
  private var lastShiftTap = Date.distantPast
  private var lastWasSpace = false
  private var lastSpaceTime = Date.distantPast
  private var lastAutocorrect: (original: String, replaced: String)?
  private let suggestions = Suggestions()
  private var heightConstraint: NSLayoutConstraint?
  private var lastLandscape = false
  private var appliedLandscape = false

  // dictation
  private var awaitingResult = false
  private var optimistic: (phase: DictationState.Phase, since: Date)?
  private var handledResultID: UUID?
  private var message: (text: String, until: Date)?
  private var observers: [DarwinObserver] = []
  private var timer: Timer?

  // views
  private var keys: [[KeyButton]] = []
  private let popup = KeyPopup()
  private let bar = UIView()
  private var slotButtons: [UIButton] = []
  private var dividers: [UIView] = []
  private let statusLabel = UILabel()
  private let levelStrip = LevelStripView()
  private let micButton = UIButton(type: .custom)
  private let spinner = UIActivityIndicatorView(style: .medium)
  private var slotTargets: [String] = []
  private var chipResult: DictationResult?

  // feedback
  private lazy var haptic = UIImpactFeedbackGenerator(style: .light)
  private var deleteTimer: Timer?
  private var deleteCount = 0

  /// Full Access (needed to read the app's results from the App Group). The simulator has no switch for it, so debug
  /// builds there act as if it were on; on a phone it is the real setting.
  private var fullAccess: Bool {
    #if DEBUG && targetEnvironment(simulator)
    return true
    #else
    return hasFullAccess
    #endif
  }

  // MARK: life cycle

  override func loadView() {
    root.onLayout = { [weak self] in self?.layoutAll() }
    inputView = root
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    let v = root
    v.addSubview(bar)
    setupBar()
    v.addSubview(popup)
    buildKeys()
    requestSupplementaryLexicon { [weak self] lexicon in self?.suggestions.load(lexicon) }
    observers = [
      DarwinObserver(Darwin.stateChanged) { [weak self] in self?.refreshDictationUI() },
      DarwinObserver(Darwin.resultChanged) { [weak self] in self?.handleResult() },
    ]
    handledResultID = fullAccess ? SharedStore.latest()?.id : nil
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    applyHeight()
    updateAutoShift()
    refreshAll()
    timer?.invalidate()
    timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refreshDictationUI() }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    timer?.invalidate(); timer = nil
    deleteTimer?.invalidate(); deleteTimer = nil
  }

  override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
    super.viewWillTransition(to: size, with: coordinator)
    coordinator.animate(alongsideTransition: { _ in self.applyHeight(for: size) }, completion: nil)
  }

  override func textWillChange(_ textInput: UITextInput?) {}

  override func textDidChange(_ textInput: UITextInput?) {
    // The host changed the text or moved the cursor: auto-capitalisation and suggestions follow.
    updateAutoShift()
    refreshSuggestions()
    let dark = textDocumentProxy.keyboardAppearance == .dark
    if dark { overrideUserInterfaceStyle = .dark } else if textDocumentProxy.keyboardAppearance == .light { overrideUserInterfaceStyle = .light } else { overrideUserInterfaceStyle = .unspecified }
    updateReturnKey()
  }

  // MARK: geometry

  /// iPhone landscape is at least 568 pt wide, portrait at most 440 pt.
  /// iPhone landscape is at least 568 pt wide, portrait at most 440 pt.
  private var isLandscape: Bool { (root.bounds.width > 0 ? root.bounds.width : UIScreen.main.bounds.width) > 500 }
  private var barHeight: CGFloat { isLandscape ? 32 : 46 }
  private var topPad: CGFloat { isLandscape ? 4 : 8 }
  private var rowGap: CGFloat { isLandscape ? 5 : 11 }
  /// The system gives a keyboard extension about 226 pt on a portrait iPhone and about 160 pt in landscape (it caps
  /// whatever height is asked for, and clips what does not fit), so the four rows are sized to fit those.
  private var totalHeight: CGFloat { isLandscape ? 160 : 226 }
  private var rowHeight: CGFloat { (totalHeight - barHeight - topPad - 4 - 3 * rowGap) / 4 }

  private func applyHeight(for size: CGSize? = nil) {
    let w = size?.width ?? root.window?.bounds.width ?? UIScreen.main.bounds.width
    let h = w > 500 ? CGFloat(160) : 226
    if let c = heightConstraint { c.constant = h } else {
      let c = root.heightAnchor.constraint(equalToConstant: h)
      c.priority = UILayoutPriority(999)
      c.isActive = true
      heightConstraint = c
    }
  }

  private func layoutAll() {
    let W = root.bounds.width
    guard W > 0 else { return }
    if appliedLandscape != isLandscape { appliedLandscape = isLandscape; applyHeight(for: CGSize(width: W, height: 0)) }
    let bh = barHeight
    bar.frame = CGRect(x: 0, y: 0, width: W, height: bh)
    layoutBar(width: W, height: bh)
    layoutKeys(width: W)
  }

  private func layoutBar(width W: CGFloat, height h: CGFloat) {
    let micW: CGFloat = isLandscape ? 52 : 58
    let micH = h - 10
    micButton.frame = CGRect(x: W - micW - 8, y: (h - micH) / 2, width: micW, height: micH)
    micButton.layer.cornerRadius = micH / 2.6
    spinner.center = micButton.center
    let area = CGRect(x: 4, y: 0, width: W - micW - 20, height: h)
    let n = slotButtons.count
    let cw = area.width / CGFloat(n)
    for (i, b) in slotButtons.enumerated() { b.frame = CGRect(x: area.minX + CGFloat(i) * cw, y: 3, width: cw, height: h - 6) }
    if chipResult != nil { slotButtons[0].frame.size.width = area.width }
    for (i, d) in dividers.enumerated() { d.frame = CGRect(x: area.minX + CGFloat(i + 1) * cw - 0.5, y: h * 0.25, width: 1, height: h * 0.5) }
    statusLabel.frame = area.insetBy(dx: 10, dy: 0)
    levelStrip.frame = CGRect(x: area.minX + 8, y: 6, width: area.width * 0.55, height: h - 12)
  }

  private func layoutKeys(width W: CGFloat) {
    let m: CGFloat = isLandscape ? 4 : 3, gap: CGFloat = isLandscape ? 5 : 6
    let w = (W - 2 * m - 9 * gap) / 10
    let rowH = rowHeight
    let top = barHeight + topPad
    func y(_ r: Int) -> CGFloat { top + CGFloat(r) * (rowH + rowGap) }
    let specialW = (W - 2 * m - 7 * w - 8 * gap) / 2

    for (r, row) in keys.enumerated() {
      switch r {
      case 0, 1:
        let count = CGFloat(row.count)
        let kw = r == 1 && row.count == 9 ? w : (W - 2 * m - (count - 1) * gap) / count
        let total = kw * count + gap * (count - 1)
        var x = (W - total) / 2
        for k in row { k.frame = CGRect(x: x, y: y(r), width: kw, height: rowH); x += kw + gap }
      case 2:
        let n = CGFloat(row.count - 2)
        let mid = page == .letters ? w : (W - 2 * m - 2 * specialW - (n + 1) * gap) / n
        let total = 2 * specialW + n * mid + (n + 1) * gap
        var x = (W - total) / 2
        for (i, k) in row.enumerated() {
          let kw = (i == 0 || i == row.count - 1) ? specialW : mid
          k.frame = CGRect(x: x, y: y(2), width: kw, height: rowH); x += kw + gap
        }
      default:
        let modeW = w * 1.3, returnW = w * 2.1, globeW = w * 1.1
        var x = m
        for k in row {
          switch k.kind {
          case .mode: k.frame = CGRect(x: x, y: y(3), width: modeW, height: rowH); x += modeW + gap
          case .globe: k.frame = CGRect(x: x, y: y(3), width: globeW, height: rowH); x += globeW + gap
          case .returnKey: k.frame = CGRect(x: W - m - returnW, y: y(3), width: returnW, height: rowH)
          case .space:
            let end = W - m - returnW - gap
            k.frame = CGRect(x: x, y: y(3), width: max(60, end - x), height: rowH)
          default: break
          }
        }
      }
    }
    if lastLandscape != isLandscape { lastLandscape = isLandscape; updateKeyTitles() }
  }

  // MARK: building

  private func setupBar() {
    for i in 0..<3 {
      let b = UIButton(type: .custom)
      b.titleLabel?.font = .systemFont(ofSize: 16)
      b.titleLabel?.lineBreakMode = .byTruncatingTail
      b.setTitleColor(KeyboardColors.text, for: .normal)
      b.tag = i
      b.addTarget(self, action: #selector(slotTapped(_:)), for: .touchUpInside)
      b.backgroundColor = .clear
      bar.addSubview(b); slotButtons.append(b)
      if i < 2 { let d = UIView(); d.backgroundColor = KeyboardColors.text.withAlphaComponent(0.15); bar.addSubview(d); dividers.append(d) }
    }
    statusLabel.font = .systemFont(ofSize: 15, weight: .medium)
    statusLabel.textColor = KeyboardColors.text
    statusLabel.textAlignment = .left
    statusLabel.isHidden = true
    bar.addSubview(statusLabel)
    levelStrip.isHidden = true
    bar.addSubview(levelStrip)
    micButton.layer.cornerCurve = .continuous
    micButton.addTarget(self, action: #selector(micTapped), for: .touchUpInside)
    micButton.accessibilityLabel = "Dictate with JustSayIt"
    bar.addSubview(micButton)
    spinner.color = .white
    spinner.hidesWhenStopped = true
    bar.addSubview(spinner)
  }

  private func buildKeys() {
    for row in keys { for k in row { k.removeFromSuperview() } }
    keys = []
    let rows: [[String]]
    switch page {
    case .letters: rows = [Array("qwertyuiop").map(String.init), Array("asdfghjkl").map(String.init), Array("zxcvbnm").map(String.init)]
    case .numbers: rows = [Array("1234567890").map(String.init), ["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""], [".", ",", "?", "!", "'"]]
    case .symbols: rows = [["[", "]", "{", "}", "#", "%", "^", "*", "+", "="], ["_", "\\", "|", "~", "<", ">", "€", "£", "¥", "•"], [".", ",", "?", "!", "'"]]
    }
    var built: [[KeyButton]] = []
    for (r, chars) in rows.enumerated() {
      var row: [KeyButton] = []
      if r == 2 {
        if page == .letters { let s = KeyButton(kind: .shift); wire(s); row.append(s) }
        else { let s = KeyButton(kind: .mode(page == .numbers ? "#+=" : "123")); s.setTitle(page == .numbers ? "#+=" : "123", size: 16); wire(s); row.append(s) }
      }
      for c in chars { let k = KeyButton(kind: .letter(c)); k.setTitle(c); wire(k); row.append(k) }
      if r == 2 { let d = KeyButton(kind: .delete); d.setSymbol("delete.left", size: 19, label: "Delete"); wire(d); row.append(d) }
      built.append(row)
    }
    var bottom: [KeyButton] = []
    let mode = KeyButton(kind: .mode(page == .letters ? "123" : "ABC")); mode.setTitle(page == .letters ? "123" : "ABC", size: 16); wire(mode); bottom.append(mode)
    if needsInputModeSwitchKey {
      let g = KeyButton(kind: .globe); g.setSymbol("globe", size: 19, label: "Next keyboard")
      g.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
      wire(g, actions: false); bottom.append(g)
    }
    let sp = KeyButton(kind: .space); sp.setTitle("space", size: 16); wire(sp); bottom.append(sp)
    let rt = KeyButton(kind: .returnKey); rt.setTitle("return", size: 16); wire(rt); bottom.append(rt)
    built.append(bottom)
    keys = built
    for row in keys { for k in row { root.addSubview(k) } }
    root.bringSubviewToFront(popup)
    updateKeyTitles()
    updateReturnKey()
    root.setNeedsLayout()
  }

  private func wire(_ k: KeyButton, actions: Bool = true) {
    k.onDown = { [weak self] k in self?.keyDown(k) }
    k.onUp = { [weak self] k, inside in self?.keyUp(k, inside: inside) }
    if case .space = k.kind { k.onDrag = { [weak self] _, dx in self?.dragCursor(dx) } }
  }

  // MARK: key handling

  private func keyDown(_ k: KeyButton) {
    UIDevice.current.playInputClick()
    if fullAccess { haptic.impactOccurred(intensity: 0.5) }
    if case .letter(let c) = k.kind { popup.show(displayed(c), above: k, in: root) }
    if case .delete = k.kind {
      deleteOnce()
      deleteCount = 0
      deleteTimer?.invalidate()
      deleteTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in self?.startDeleteRepeat() }
    }
    if case .space = k.kind { dragAccumulator = 0 }
  }

  private func keyUp(_ k: KeyButton, inside: Bool) {
    popup.hide()
    if case .delete = k.kind { deleteTimer?.invalidate(); deleteTimer = nil; return }
    guard inside else { return }
    switch k.kind {
    case .letter(let c): typeLetter(c)
    case .shift: shiftTapped()
    case .space: space()
    case .returnKey: returnTapped()
    case .mode(let m): page = m == "ABC" ? .letters : (m == "123" ? .numbers : .symbols); buildKeys(); updateAutoShift()
    case .globe, .delete: break
    }
  }

  private func displayed(_ c: String) -> String { page == .letters && shift != .off ? c.uppercased() : c }

  private func typeLetter(_ c: String) {
    let isWordChar = c.first?.isLetter == true || c == "'"
    if !isWordChar { commitWord(); lastAutocorrect = nil }
    textDocumentProxy.insertText(displayed(c))
    lastWasSpace = false
    if !isWordChar { lastAutocorrect = nil }
    if shift == .once { shift = .off; autoShifted = false }
    afterEdit()
  }

  private func shiftTapped() {
    if page != .letters { return }
    let now = Date()
    if shift == .caps { shift = .off }
    else if now.timeIntervalSince(lastShiftTap) < 0.35 { shift = .caps }
    else { shift = shift == .off ? .once : .off }
    autoShifted = false
    lastShiftTap = now
  }

  private func space() {
    let before = textDocumentProxy.documentContextBeforeInput ?? ""
    let now = Date()
    // Double space -> ". " (only after a word, like the system keyboard).
    if lastWasSpace, now.timeIntervalSince(lastSpaceTime) < 0.7, before.hasSuffix(" "), !before.hasSuffix("  "),
       let prev = before.dropLast().last, prev.isLetter || prev.isNumber {
      textDocumentProxy.deleteBackward()
      textDocumentProxy.insertText(". ")
      lastWasSpace = false
      lastAutocorrect = nil
      afterEdit()
      return
    }
    commitWord(trailing: " ")
    lastWasSpace = true
    lastSpaceTime = now
    afterEdit()
  }

  private func returnTapped() {
    commitWord()
    textDocumentProxy.insertText("\n")
    lastWasSpace = false; lastAutocorrect = nil
    afterEdit()
  }

  /// Applies autocorrection to the word before the cursor (called as space, return or punctuation is typed).
  /// `trailing` is typed after the word (the space).
  private func commitWord(trailing: String = "") {
    let word = Suggestions.currentWord(in: textDocumentProxy.documentContextBeforeInput)
    if !word.isEmpty, let fix = suggestions.autocorrection(for: word), fix != word {
      for _ in word { textDocumentProxy.deleteBackward() }
      textDocumentProxy.insertText(fix + trailing)
      lastAutocorrect = (word, fix)
    } else {
      if !trailing.isEmpty { textDocumentProxy.insertText(trailing) }
      lastAutocorrect = nil
    }
  }

  // MARK: delete

  private func deleteOnce() {
    if let ac = lastAutocorrect, (textDocumentProxy.documentContextBeforeInput ?? "").hasSuffix(ac.replaced + " ") {
      // Backspace right after an autocorrection puts back what was typed.
      for _ in 0..<(ac.replaced.count + 1) { textDocumentProxy.deleteBackward() }
      textDocumentProxy.insertText(ac.original)
      lastAutocorrect = nil
    } else {
      textDocumentProxy.deleteBackward()
    }
    lastWasSpace = false
    afterEdit()
  }

  private func startDeleteRepeat() {
    deleteTimer?.invalidate()
    deleteCount = 0
    func schedule(_ interval: TimeInterval) {
      deleteTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] t in
        guard let self else { t.invalidate(); return }
        self.textDocumentProxy.deleteBackward()
        self.deleteCount += 1
        if self.deleteCount == 8 { t.invalidate(); schedule(0.045) }          // speeds up
        if self.deleteCount % 5 == 0 { self.afterEdit() }
      }
    }
    schedule(0.1)
  }

  // MARK: cursor drag on the space bar

  private var dragAccumulator: CGFloat = 0
  private func dragCursor(_ dx: CGFloat) {
    dragAccumulator += dx
    let step: CGFloat = 9
    while abs(dragAccumulator) >= step {
      let dir = dragAccumulator > 0 ? 1 : -1
      textDocumentProxy.adjustTextPosition(byCharacterOffset: dir)
      dragAccumulator -= CGFloat(dir) * step
    }
  }

  // MARK: shift, titles, return key

  private func updateAutoShift() {
    guard page == .letters, shift != .caps else { return }
    let before = textDocumentProxy.documentContextBeforeInput ?? ""
    var want = false
    switch textDocumentProxy.autocapitalizationType ?? .sentences {
    case .none: want = false
    case .allCharacters: want = true
    case .words: want = before.isEmpty || before.last?.isWhitespace == true
    case .sentences:
      if before.isEmpty { want = true }
      else {
        let trimmed = before.reversed().drop(while: { $0 == " " })
        let hadSpace = before.hasSuffix(" ") || before.hasSuffix("\n")
        if before.hasSuffix("\n") { want = true }
        else if hadSpace, let last = trimmed.first, ".!?".contains(last) { want = true }
      }
    @unknown default: want = false
    }
    if want && shift == .off { shift = .once; autoShifted = true }
    else if !want && autoShifted && shift == .once { shift = .off }
  }

  private func updateKeyTitles() {
    for row in keys {
      for k in row {
        switch k.kind {
        case .letter(let c):
          let size: CGFloat = isLandscape ? 18 : 22
          k.setTitle(page == .letters && shift != .off ? c.uppercased() : c, size: size)
        case .shift:
          k.setSymbol(shift == .caps ? "capslock.fill" : (shift == .once ? "shift.fill" : "shift"), size: 19, label: "Shift")
          k.isOn = shift != .off
        default: break
        }
      }
    }
  }

  private func updateReturnKey() {
    guard let rt = keys.last?.first(where: { $0.kind == .returnKey }) else { return }
    let (title, accent): (String, Bool)
    switch textDocumentProxy.returnKeyType ?? .default {
    case .go: (title, accent) = ("go", true)
    case .search, .google, .yahoo: (title, accent) = ("search", true)
    case .send: (title, accent) = ("send", true)
    case .next: (title, accent) = ("next", false)
    case .done: (title, accent) = ("done", true)
    case .join: (title, accent) = ("join", true)
    case .route: (title, accent) = ("route", true)
    case .continue: (title, accent) = ("continue", false)
    case .emergencyCall: (title, accent) = ("call", false)
    default: (title, accent) = ("return", false)
    }
    rt.setTitle(title, size: 16)
    rt.isAccent = accent
  }

  private func afterEdit() {
    updateAutoShift()
    refreshSuggestions()
  }

  private func refreshAll() { updateKeyTitles(); updateReturnKey(); refreshDictationUI() }

  // MARK: suggestions strip

  @objc private func slotTapped(_ b: UIButton) {
    if let chip = chipResult, slotTargets.first == "chip" { insertDictation(chip); return }
    guard b.tag < slotTargets.count else { return }
    let target = slotTargets[b.tag]
    let word = Suggestions.currentWord(in: textDocumentProxy.documentContextBeforeInput)
    for _ in word { textDocumentProxy.deleteBackward() }
    textDocumentProxy.insertText(target + " ")
    lastAutocorrect = nil
    lastWasSpace = true; lastSpaceTime = Date()
    afterEdit()
  }

  /// Which of the strip's three states shows: dictation status wins, then the "insert last dictation" chip, then words.
  private func refreshSuggestions() {
    guard showsSuggestions else { return }
    let word = Suggestions.currentWord(in: textDocumentProxy.documentContextBeforeInput)
    chipResult = nil
    slotTargets = []
    for b in slotButtons { b.setTitle(nil, for: .normal); b.titleLabel?.font = .systemFont(ofSize: 16); b.isHidden = false }
    for d in dividers { d.isHidden = false }
    if word.isEmpty {
      // Nothing typed: offer the last dictation that was not inserted yet.
      if fullAccess, let r = SharedStore.latest(), !r.inserted, Date().timeIntervalSince(r.date) < 900 {
        chipResult = r
        layoutBar(width: bar.bounds.width, height: bar.bounds.height)
        slotTargets = ["chip"]
        let preview = r.text.replacingOccurrences(of: "\n", with: " ")
        let b = slotButtons[0]
        b.setTitle("Insert: \(preview)", for: .normal)
        b.setTitleColor(KeyboardColors.blue, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
        slotButtons[1].isHidden = true; slotButtons[2].isHidden = true
        for d in dividers { d.isHidden = true }
        return
      }
      for b in slotButtons { b.setTitleColor(KeyboardColors.text, for: .normal) }
      return
    }
    layoutBar(width: bar.bounds.width, height: bar.bounds.height)
    let slots = suggestions.slots(for: word)
    for (i, s) in slots.prefix(3).enumerated() {
      slotButtons[i].setTitle(s.title, for: .normal)
      slotButtons[i].setTitleColor(KeyboardColors.text, for: .normal)
      slotButtons[i].titleLabel?.font = .systemFont(ofSize: 16, weight: i == 1 || slots.count == 1 ? .semibold : .regular)
      slotTargets.append(s.insert)
    }
  }

  private var showsSuggestions: Bool { statusLabel.isHidden && levelStrip.isHidden }

  // MARK: dictation

  private var currentState: DictationState {
    fullAccess ? SharedStore.state() : DictationState()
  }

  @objc private func micTapped() {
    UIDevice.current.playInputClick()
    if fullAccess { haptic.impactOccurred(intensity: 0.7) }
    guard fullAccess else {
      flash("Turn on Allow Full Access in Settings > Keyboards > JustSayIt to use the mic")
      return
    }
    let st = currentState
    if st.isLive {
      switch optimistic?.phase ?? st.phase {
      case .idle:
        awaitingResult = true
        optimistic = (.recording, Date())
        Darwin.post(Darwin.startRequested)
      case .recording:
        optimistic = (.transcribing, Date())
        Darwin.post(Darwin.stopRequested)
      case .transcribing: break
      }
      refreshDictationUI()
    } else {
      // No session yet: open the app once. It opens the microphone, then the user swipes back.
      awaitingResult = false
      if !openApp(AppGroup.dictateURL) { flash("Could not open JustSayIt. Open the app once, then try again.") }
    }
  }

  private func flash(_ text: String) {
    message = (text, Date().addingTimeInterval(4))
    refreshDictationUI()
  }

  /// Keyboard extensions have no `UIApplication.shared`; the app object is at the end of the responder chain.
  @discardableResult
  private func openApp(_ url: URL) -> Bool {
    var r: UIResponder? = self
    let sel = NSSelectorFromString("openURL:options:completionHandler:")
    while let cur = r {
      if cur is UIApplication, cur.responds(to: sel) {
        typealias Fn = @convention(c) (AnyObject, Selector, URL, [UIApplication.OpenExternalURLOptionsKey: Any], ((Bool) -> Void)?) -> Void
        let imp = cur.method(for: sel)
        unsafeBitCast(imp, to: Fn.self)(cur, sel, url, [:], nil)
        return true
      }
      r = cur.next
    }
    return false
  }

  private func handleResult() {
    guard fullAccess, let r = SharedStore.latest(), r.id != handledResultID else { refreshDictationUI(); return }
    handledResultID = r.id
    optimistic = nil
    if awaitingResult, r.source == "keyboard", !r.inserted {
      awaitingResult = false
      insertDictation(r)
    }
    refreshDictationUI()
  }

  private func insertDictation(_ r: DictationResult) {
    var text = r.text
    let before = textDocumentProxy.documentContextBeforeInput ?? ""
    if let last = before.last, !last.isWhitespace, !"([{\"'".contains(last) { text = " " + text }
    textDocumentProxy.insertText(text)
    SharedStore.markInserted(r.id)
    lastWasSpace = false; lastAutocorrect = nil
    afterEdit()
    refreshDictationUI()
  }

  /// Redraws the strip and the mic button from the app's state.
  private func refreshDictationUI() {
    let st = currentState
    if let m = message, m.until < Date() { message = nil }
    if let o = optimistic, Date().timeIntervalSince(o.since) > 2.5, st.phase != o.phase { optimistic = nil }
    let live = st.isLive
    var phase: DictationState.Phase = live ? st.phase : .idle
    if live, let o = optimistic { phase = o.phase }
    if !live { optimistic = nil }

    spinner.stopAnimating()
    var micColor = live ? KeyboardColors.blue : KeyboardColors.blueWash
    var micSymbol = "mic.fill"
    var tint = live ? UIColor.white : KeyboardColors.blue
    var strip: UIView?   // which status view shows

    if let m = message {
      statusLabel.text = m.text; statusLabel.font = .systemFont(ofSize: 13, weight: .medium); statusLabel.numberOfLines = 2
      strip = statusLabel
    } else {
      switch phase {
      case .recording:
        micColor = KeyboardColors.danger; micSymbol = "stop.fill"; tint = .white
        levelStrip.levels = (levelStrip.levels + [st.level]).suffix(40).map { $0 }
        statusLabel.text = nil
        strip = levelStrip
      case .transcribing:
        micColor = KeyboardColors.blue; micSymbol = ""; tint = .white
        statusLabel.text = "Writing it down…"; statusLabel.font = .systemFont(ofSize: 15, weight: .medium); statusLabel.numberOfLines = 1
        spinner.startAnimating()
        strip = statusLabel
      case .idle:
        levelStrip.levels = []
      }
    }
    statusLabel.isHidden = strip !== statusLabel
    levelStrip.isHidden = strip !== levelStrip
    for b in slotButtons { b.isHidden = strip != nil }
    for d in dividers { d.isHidden = strip != nil }
    micButton.backgroundColor = micColor
    micButton.setImage(micSymbol.isEmpty ? nil : UIImage(systemName: micSymbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .semibold)), for: .normal)
    micButton.tintColor = tint
    micButton.accessibilityLabel = live ? (phase == .recording ? "Stop JustSayIt dictation" : "Dictate with JustSayIt") : "Open JustSayIt to start dictation"
    if strip == nil { refreshSuggestions() }
  }
}
