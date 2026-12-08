import AppKit
import ApplicationServices

/// Puts text on the pasteboard, presses ⌘V in the frontmost app, then restores the old pasteboard.
///
/// Our temporary pasteboard item carries the two marker types that clipboard managers look for (nspasteboard.org):
/// `TransientType` ("this is a temporary copy, don't record it") and `ConcealedType` ("this is sensitive, don't show
/// or keep it"). It is also written "this Mac only" (`.currentHostOnly`), so Universal Clipboard never sends a
/// dictated sentence to the phone or iPad. Dictated text can be private, and without these a clipboard history app
/// or another device would store every sentence.
///
/// The restore of the old pasteboard is pending for 0.6 s after each paste. Quit and SIGTERM / SIGHUP / SIGINT run it
/// at once (`restorePending`), so leaving the app mid-paste never leaves the dictated text on the clipboard. (A crash
/// still can: nothing runs after a crash.)
@MainActor
enum Paster {
  static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
  static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

  /// What puts the old pasteboard back, and the timer that calls it. Both nil when nothing is pending.
  private static var restoreAction: (() -> Void)?
  private static var restoreTimer: DispatchWorkItem?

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
    /// Accessibility is not allowed, so ⌘V can't be pressed (the text is left on the clipboard).
    case noAccessibility
  }

  /// Is a text box focused in the app in front? Asked through Accessibility (`kAXFocusedUIElementAttribute`, then its
  /// role and whether its `AXValue` can be set). `.unknown` when the app does not describe itself (many Electron and
  /// custom-drawn apps): then the paste is tried anyway.
  enum FocusState { case editable, notEditable, unknown }

  static func focusState() -> FocusState {
    var focused: CFTypeRef?
    let err = AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute as CFString, &focused)
    switch err {
    case .success: break
    case .noValue: return .notEditable   // nothing has the keyboard focus
    default: return .unknown             // the app does not answer
    }
    guard let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return .unknown }
    let el = focused as! AXUIElement
    var roleRef: CFTypeRef?
    let role = (AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &roleRef) == .success ? roleRef as? String : nil) ?? ""
    if ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role) { return .editable }
    var settable = DarwinBoolean(false)
    if AXUIElementIsAttributeSettable(el, kAXValueAttribute as CFString, &settable) == .success, settable.boolValue { return .editable }
    // Roles that are clearly not a place to type. Everything else (web areas, groups, custom views) stays unknown.
    let never: Set<String> = ["AXButton", "AXStaticText", "AXImage", "AXList", "AXRow", "AXTable", "AXOutline", "AXScrollArea",
                              "AXWindow", "AXToolbar", "AXMenuItem", "AXMenuBarItem", "AXMenu", "AXMenuBar", "AXCheckBox",
                              "AXRadioButton", "AXTabGroup", "AXSplitGroup", "AXColumn", "AXSlider", "AXPopUpButton", "AXDockItem"]
    return never.contains(role) ? .notEditable : .unknown
  }

  /// Presses ⌘V in the app in front, then restores the old pasteboard. Never activates this app.
  @discardableResult
  static func paste(_ text: String) -> Outcome {
    // A restore from the previous paste must be finished first, or our own old text would be saved as "the user's
    // clipboard" and put back for good.
    restorePending()
    let out = PasteText.forTarget(text, terminal: frontmostIsTerminal)
    guard !out.isEmpty else { return .pasted }

    // No text box focused: do not press ⌘V into a Finder window or a button (and leave the clipboard alone).
    if isTrusted(prompt: false), !frontmostIsTerminal, focusState() == .notEditable { return .noTarget }

    let pb = NSPasteboard.general
    // Keep every type of every item (images, files, rich text, and the markers a password manager set), so the
    // restore below puts back exactly what was there.
    let saved: [[(NSPasteboard.PasteboardType, Data)]] = (pb.pasteboardItems ?? []).map { item in
      item.types.compactMap { t in item.data(forType: t).map { (t, $0) } }
    }
    _ = pb.prepareForNewContents(with: [.currentHostOnly])
    pb.writeObjects([tempItem(out)])
    let ours = pb.changeCount

    guard isTrusted(prompt: true) else { return .noAccessibility }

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
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: timer)
    return .pasted
  }

  /// "Recent" menu: put the text on the clipboard for a manual paste (still marked and this-Mac-only, so history
  /// tools and other devices skip it). Same line-break rules as a paste into the app in front.
  static func copy(_ text: String) {
    restorePending()
    let out = PasteText.forTarget(text, terminal: frontmostIsTerminal)
    guard !out.isEmpty else { return }
    let pb = NSPasteboard.general
    _ = pb.prepareForNewContents(with: [.currentHostOnly])
    pb.writeObjects([tempItem(out)])
  }
}
