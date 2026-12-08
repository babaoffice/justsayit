import AppKit
import SwiftUI

/// The look the overlay pill and the result card share: a system material (vibrancy, follows light and dark mode),
/// continuous rounded corners, a hairline edge, and the system font and SF Symbols for everything on top.
enum Glass {
  // Theo Design System colours, shared with the window through `Theme`. Blue is the primary, the level meter and the
  // Analysing state; green only the success tick and "Copied". `ink` is fixed (text on bright fills), not adaptive.
  static let blue = Theme.blue
  static let blueHover = Theme.blueHover
  static let blueText = Theme.blueText
  static let green = Theme.green
  static let ink = Color(hex: 0x101827)
  static let danger = Theme.danger
  static let dangerText = Theme.danger

  /// A borderless panel's content view: `NSVisualEffectView` material with the SwiftUI `content` on top.
  /// The panel is transparent and takes its shadow from the rounded shape.
  @MainActor
  static func container<V: View>(_ content: V, cornerRadius: CGFloat) -> (container: NSVisualEffectView, host: NSHostingView<V>) {
    let bg = NSVisualEffectView()
    bg.material = .hudWindow
    bg.blendingMode = .behindWindow
    bg.state = .active
    bg.wantsLayer = true
    bg.layer?.cornerRadius = cornerRadius
    bg.layer?.cornerCurve = .continuous
    bg.layer?.masksToBounds = true
    bg.layer?.borderWidth = 0.5
    bg.layer?.borderColor = NSColor.separatorColor.cgColor
    let host = FirstMouseHostingView(rootView: content)
    host.translatesAutoresizingMaskIntoConstraints = false
    bg.addSubview(host)
    NSLayoutConstraint.activate([
      host.leadingAnchor.constraint(equalTo: bg.leadingAnchor),
      host.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
      host.topAnchor.constraint(equalTo: bg.topAnchor),
      host.bottomAnchor.constraint(equalTo: bg.bottomAnchor),
    ])
    return (bg, host)
  }

  /// The screen the mouse is on.
  @MainActor
  static func currentScreen() -> NSScreen {
    let mouse = NSEvent.mouseLocation
    return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
  }
}

/// A hosting view that takes the very first click, even when its panel is not the key window (our panels never are),
/// so a button in the result card works with one click and without taking the focus from the app being typed into.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }
}

/// "m:ss".
func clockText(_ seconds: Int) -> String {
  String(format: "%d:%02d", max(0, seconds) / 60, max(0, seconds) % 60)
}

/// Mode names as shown in the card and the windows.
func modeLabel(_ raw: String) -> String {
  switch raw {
  case "written": return "Written"
  case "raw": return "Raw"
  default: return "Spoken"
  }
}

/// "Cantonese" for "yue" (nil when unknown).
func languageName(_ lang: String?) -> String? {
  guard let l = lang?.lowercased(), !l.isEmpty else { return nil }
  let base = String(l.split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? "")
  return Locale(identifier: "en").localizedString(forLanguageCode: base)
}
