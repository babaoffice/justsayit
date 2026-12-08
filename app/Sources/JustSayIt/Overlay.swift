import AppKit

/// Small non-activating floating pill at the bottom-centre of the screen with the mouse.
final class Overlay {
  private let panel: NSPanel
  private let label = NSTextField(labelWithString: "")
  private let meter = LevelMeterView(frame: NSRect(x: 0, y: 0, width: 44, height: 18))
  private var hideTimer: Timer?

  init() {
    panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 150, height: 34),
                    styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    panel.isFloatingPanel = true
    panel.level = .statusBar
    panel.hasShadow = true
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.ignoresMouseEvents = true
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

    let bg = NSVisualEffectView(frame: panel.contentView!.bounds)
    bg.material = .hudWindow
    bg.state = .active
    bg.wantsLayer = true
    bg.layer?.cornerRadius = 17
    bg.layer?.masksToBounds = true
    bg.autoresizingMask = [.width, .height]
    panel.contentView = bg

    label.font = .systemFont(ofSize: 13, weight: .medium)
    label.textColor = .labelColor
    label.lineBreakMode = .byTruncatingTail
    let stack = NSStackView(views: [meter, label])
    stack.orientation = .horizontal
    stack.spacing = 8
    stack.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
    stack.translatesAutoresizingMaskIntoConstraints = false
    bg.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerYAnchor.constraint(equalTo: bg.centerYAnchor),
      stack.leadingAnchor.constraint(equalTo: bg.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
      meter.widthAnchor.constraint(equalToConstant: 44),
      meter.heightAnchor.constraint(equalToConstant: 18),
    ])
  }

  func showListening() { show("Listening", meter: true) }
  func showProcessing() { show("Processing…", meter: false) }
  func showError(_ text: String) { show(text, meter: false); hide(after: 3.5) }
  /// A short, neutral message (not an error), e.g. "No speech heard".
  func showNotice(_ text: String) { show(text, meter: false); hide(after: 1.5) }

  func setLevel(_ level: Float) { meter.push(level) }

  func hide(after delay: TimeInterval = 0) {
    hideTimer?.invalidate()
    if delay <= 0 { panel.orderOut(nil); return }
    hideTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in self?.panel.orderOut(nil) }
  }

  private func show(_ text: String, meter showMeter: Bool) {
    hideTimer?.invalidate()
    label.stringValue = text
    meter.isHidden = !showMeter
    meter.reset()
    label.sizeToFit()
    let width = min(420, 28 + label.frame.width + (showMeter ? 52 : 0))
    let mouse = NSEvent.mouseLocation
    let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
    let f = screen.visibleFrame
    panel.setFrame(NSRect(x: f.midX - width / 2, y: f.minY + 60, width: width, height: 34), display: true)
    panel.orderFrontRegardless()
  }
}

/// A few bars showing recent input level, newest on the right.
final class LevelMeterView: NSView {
  private var history = [Float](repeating: 0, count: 7)

  func reset() { history = [Float](repeating: 0, count: history.count); needsDisplay = true }

  func push(_ level: Float) {
    history.removeFirst()
    history.append(level)
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    let n = history.count
    let gap: CGFloat = 3
    let w = (bounds.width - gap * CGFloat(n - 1)) / CGFloat(n)
    for (i, v) in history.enumerated() {
      let h = max(3, CGFloat(v) * bounds.height)
      let r = NSRect(x: CGFloat(i) * (w + gap), y: (bounds.height - h) / 2, width: w, height: h)
      NSColor.systemRed.setFill()
      NSBezierPath(roundedRect: r, xRadius: w / 2, yRadius: w / 2).fill()
    }
  }
}
