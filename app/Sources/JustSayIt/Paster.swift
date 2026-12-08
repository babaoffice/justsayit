import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Puts text on the pasteboard, presses ⌘V in the frontmost app, then restores the old pasteboard.
///
/// Our temporary pasteboard item carries the two marker types that clipboard managers look for (nspasteboard.org):
/// `TransientType` ("this is a temporary copy, don't record it") and `ConcealedType` ("this is sensitive, don't show
/// or keep it"). It is also written "this Mac only" (`.currentHostOnly`), so Universal Clipboard never sends a
/// dictated sentence to the phone or iPad. Dictated text can be private, and without these a clipboard history app
/// or another device would store every sentence.
///
/// The restore of the old pasteboard is pending for 0.6 s (native apps) or 1.5 s (Electron / browsers) after each paste. Quit and SIGTERM / SIGHUP / SIGINT run it
/// at once (`restorePending`), so leaving the app mid-paste never leaves the dictated text on the clipboard. (A crash
/// still can: nothing runs after a crash.)
@MainActor
enum Paster {
  static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
  static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

  /// What puts the old pasteboard back, and the timer that calls it. Both nil when nothing is pending.
  private static var restoreAction: (() -> Void)?
  private static var restoreTimer: DispatchWorkItem?
  /// The 90 s auto-clear of a copy made by `copy(_:)`, and the pasteboard change it belongs to.
  private static var copyClearTimer: DispatchWorkItem?
  private static var copyChangeCount = -1

  static func isTrusted(prompt: Bool) -> Bool {
    let opts = ["AXTrustedCheckOptionPrompt": prompt] as CFDictionary
    return AXIsProcessTrustedWithOptions(opts)
  }

  /// Runs the pending pasteboard restore now, if there is one. Safe to call any time.
  static func restorePending() {
    restoreTimer?.cancel()
    restoreTimer = nil
    let action = restoreAction
    restoreAction = nil
    action?()
  }

  /// Clears our own copy (see `copy(_:)`) now if the clipboard has not changed since. Quit calls this.
  static func clearPendingCopy() {
    copyClearTimer?.cancel()
    copyClearTimer = nil
    let pb = NSPasteboard.general
    if copyChangeCount >= 0, pb.changeCount == copyChangeCount { pb.clearContents() }
    copyChangeCount = -1
  }

  /// How long to wait before the old clipboard comes back: longer for Electron / browser apps (see `PasteText.restoreDelay`).
  private static func restoreDelay() -> TimeInterval {
    let app = NSWorkspace.shared.frontmostApplication
    var frameworks: [String]?
    if let url = app?.bundleURL {
      frameworks = try? FileManager.default.contentsOfDirectory(atPath: url.appendingPathComponent("Contents/Frameworks").path)
      // No Frameworks folder but a real bundle: a plain native app.
      if frameworks == nil, FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents").path) { frameworks = [] }
    }
    return PasteText.restoreDelay(bundleID: app?.bundleIdentifier, frameworks: frameworks)
  }

  /// True when the app in front is a terminal (see `PasteText`).
  private static var frontmostIsTerminal: Bool {
    PasteText.isTerminal(bundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
  }

  /// A pasteboard item holding the (already safe) text plus the "temporary, sensitive" markers.
  private static func tempItem(_ text: String) -> NSPasteboardItem {
    let item = NSPasteboardItem()
    item.setString(text, forType: .string)
    item.setData(Data(), forType: transientType)
    item.setData(Data(), forType: concealedType)
    return item
  }

  /// How a paste ended. Anything but `.pasted` makes the result card stay on screen until it is closed.
  enum Outcome: Equatable {
    case pasted
    /// No text field has the focus (nothing was pasted, the clipboard was not touched).
    case noTarget
    /// Accessibility is not allowed, so ⌘V can't be pressed (the clipboard was not touched; the card's Copy does it).
    case noAccessibility
    /// A password field has the focus (or secure keyboard input is on and the focus is unknown): nothing was pasted,
    /// the clipboard was not touched, and the caller must not save the text or show it.
    case secureField
  }

  /// Is a text box focused in the app in front? Asked through Accessibility (`kAXFocusedUIElementAttribute`, then its
  /// role and whether its `AXValue` can be set). `.unknown` when the app does not describe itself (many Electron and
  /// custom-drawn apps): then the paste is tried anyway.
  typealias FocusState = PasteText.Focus   // .editable, .notEditable, .secure, .unknown

  /// Longest wait for one Accessibility answer. A hung app in front must not freeze JustSayIt (the default is 6 s).
  private static let axTimeout: Float = 0.3

  static func focusState() -> FocusState {
    let systemWide = AXUIElementCreateSystemWide()
    AXUIElementSetMessagingTimeout(systemWide, axTimeout)
    var focused: CFTypeRef?
    let err = AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focused)
    // No answer, no value, a timeout: all "unsure" (classify turns it into .unknown, or .notEditable for the Finder
    // desktop, or .secure while secure input is on). Electron apps often answer .noValue with a text box focused.
    guard err == .success, let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return classify(nil, nil, false) }
    let el = focused as! AXUIElement
    AXUIElementSetMessagingTimeout(el, axTimeout)
    func string(_ attr: String) -> String? {
      var ref: CFTypeRef?
      return AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success ? ref as? String : nil
    }
    var settable = DarwinBoolean(false)
    let canSet = AXUIElementIsAttributeSettable(el, kAXValueAttribute as CFString, &settable) == .success && settable.boolValue
    return classify(string(kAXRoleAttribute), string(kAXSubroleAttribute), canSet)
  }

  private static func classify(_ role: String?, _ subrole: String?, _ settable: Bool) -> FocusState {
    PasteText.classifyFocus(role: role, subrole: subrole, valueSettable: settable, secureEventInput: IsSecureEventInputEnabled(),
                            frontBundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
  }

  /// Presses ⌘V in the app in front, then restores the old pasteboard. Never activates this app.
  @discardableResult
  static func paste(_ text: String) -> Outcome {
    // A restore from the previous paste must be finished first, or our own old text would be saved as "the user's
    // clipboard" and put back for good.
    restorePending()
    let out = PasteText.forTarget(text, terminal: frontmostIsTerminal)
    guard !out.isEmpty else { return .pasted }

    // Decide BEFORE the pasteboard is touched: a password field, missing Accessibility and "no text box" all leave
    // the clipboard exactly as it was (the card's Copy button does the copying later).
    let trusted = isTrusted(prompt: false)
    switch PasteText.decide(focus: focusState(), trusted: trusted, terminal: frontmostIsTerminal) {
    case .secure: return .secureField
    case .noAccessibility:
      _ = isTrusted(prompt: true)   // shows macOS's Accessibility prompt
      return .noAccessibility
    case .noTarget: return .noTarget
    case .paste: break
    }

    let delay = restoreDelay()
    let pb = NSPasteboard.general
    // Keep every type of every item (images, files, rich text, and the markers a password manager set), so the
    // restore below puts back exactly what was there.
    let saved: [[(NSPasteboard.PasteboardType, Data)]] = (pb.pasteboardItems ?? []).map { item in
      item.types.compactMap { t in item.data(forType: t).map { (t, $0) } }
    }
    _ = pb.prepareForNewContents(with: [.currentHostOnly])
    pb.writeObjects([tempItem(out)])
    let ours = pb.changeCount

    let src = CGEventSource(stateID: .combinedSessionState)
    let down = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: true)   // 9 = V
    let up = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: false)
    down?.flags = .maskCommand
    up?.flags = .maskCommand
    down?.post(tap: .cghidEventTap)
    up?.post(tap: .cghidEventTap)

    restoreAction = {
      guard pb.changeCount == ours else { return }   // something else copied meanwhile: leave it
      pb.clearContents()                             // our dictated text must not stay behind
      guard !saved.isEmpty else { return }
      let items = saved.map { entries -> NSPasteboardItem in
        let item = NSPasteboardItem()
        for (t, d) in entries { item.setData(d, forType: t) }
        return item
      }
      pb.writeObjects(items)
    }
    let timer = DispatchWorkItem { Paster.restorePending() }
    restoreTimer = timer
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: timer)
    return .pasted
  }

  /// Card, "Recent" menu and History: put the text on the clipboard for a manual paste (still marked and this-Mac-only,
  /// so history tools and other devices skip it). Same line-break rules as a paste into the app in front. If nothing
  /// else is copied within 90 s (`changeCount` unchanged) the clipboard is cleared again, so the text does not sit
  /// there for hours.
  static func copy(_ text: String) {
    restorePending()
    let out = PasteText.forTarget(text, terminal: frontmostIsTerminal)
    guard !out.isEmpty else { return }
    let pb = NSPasteboard.general
    _ = pb.prepareForNewContents(with: [.currentHostOnly])
    pb.writeObjects([tempItem(out)])
    copyClearTimer?.cancel()
    copyChangeCount = pb.changeCount
    let timer = DispatchWorkItem { Paster.clearPendingCopy() }
    copyClearTimer = timer
    DispatchQueue.main.asyncAfter(deadline: .now() + PasteText.copyClearDelay, execute: timer)
  }
}
