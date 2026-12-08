import AppKit
import ApplicationServices

/// Puts text on the pasteboard, presses ⌘V in the frontmost app, then restores the old pasteboard.
///
/// Our temporary pasteboard item carries the two marker types that clipboard managers and Universal Clipboard
/// style tools look for (nspasteboard.org): `TransientType` ("this is a temporary copy, don't record it") and
/// `ConcealedType` ("this is sensitive, don't show or keep it"). Dictated text can be private, and without the
/// markers a clipboard history app would store every sentence.
enum Paster {
  static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
  static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")

  static func isTrusted(prompt: Bool) -> Bool {
    let opts = ["AXTrustedCheckOptionPrompt": prompt] as CFDictionary
    return AXIsProcessTrustedWithOptions(opts)
  }

  /// Only plain text may go to the focused app: no control characters (escape sequences, NUL) and no invisible
  /// right-to-left overrides that make text read differently from what it is. Newlines and tabs stay.
  static func plain(_ text: String) -> String {
    String(String.UnicodeScalarView(text.unicodeScalars.filter { u in
      switch u.value {
      case 0x09, 0x0A: return true
      case 0x00...0x1F, 0x7F...0x9F, 0x2028, 0x2029, 0x202A...0x202E, 0x2066...0x2069, 0xFEFF, 0xFFF9...0xFFFB: return false
      default: return true
      }
    }))
  }

  /// A pasteboard item holding the text plus the "temporary, sensitive" markers.
  private static func tempItem(_ text: String) -> NSPasteboardItem {
    let item = NSPasteboardItem()
    item.setString(plain(text), forType: .string)
    item.setData(Data(), forType: transientType)
    item.setData(Data(), forType: concealedType)
    return item
  }

  /// Returns false if Accessibility is missing (text is then left on the clipboard).
  @discardableResult
  static func paste(_ text: String) -> Bool {
    let pb = NSPasteboard.general
    // Keep every type of every item (images, files, rich text, and the markers a password manager set), so the
    // restore below puts back exactly what was there.
    let saved: [[(NSPasteboard.PasteboardType, Data)]] = (pb.pasteboardItems ?? []).map { item in
      item.types.compactMap { t in item.data(forType: t).map { (t, $0) } }
    }
    pb.clearContents()
    pb.writeObjects([tempItem(text)])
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
      pb.clearContents()                             // our dictated text must not stay behind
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

  /// "Recent" menu: put the text on the clipboard for a manual paste (still marked, so history tools skip it).
  static func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.writeObjects([tempItem(text)])
  }
}
