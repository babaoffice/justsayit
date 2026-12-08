import AppKit
import ApplicationServices

/// Puts text on the pasteboard, presses ⌘V in the frontmost app, then restores the old pasteboard.
enum Paster {
  static func isTrusted(prompt: Bool) -> Bool {
    let opts = ["AXTrustedCheckOptionPrompt": prompt] as CFDictionary
    return AXIsProcessTrustedWithOptions(opts)
  }

  /// Returns false if Accessibility is missing (text is then left on the clipboard).
  @discardableResult
  static func paste(_ text: String) -> Bool {
    let pb = NSPasteboard.general
    let saved: [[(NSPasteboard.PasteboardType, Data)]] = (pb.pasteboardItems ?? []).map { item in
      item.types.compactMap { t in item.data(forType: t).map { (t, $0) } }
    }
    pb.clearContents()
    pb.setString(text, forType: .string)
    let ours = pb.changeCount

    guard isTrusted(prompt: true) else { return false }

    let src = CGEventSource(stateID: .combinedSessionState)
    let down = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: true)   // 9 = V
    let up = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: false)
    down?.flags = .maskCommand
    up?.flags = .maskCommand
    down?.post(tap: .cghidEventTap)
    up?.post(tap: .cghidEventTap)

    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
      guard pb.changeCount == ours else { return }   // something else copied meanwhile: leave it
      pb.clearContents()
      guard !saved.isEmpty else { return }
      let items = saved.map { entries -> NSPasteboardItem in
        let item = NSPasteboardItem()
        for (t, d) in entries { item.setData(d, forType: t) }
        return item
      }
      pb.writeObjects(items)
    }
    return true
  }

  static func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }
}
