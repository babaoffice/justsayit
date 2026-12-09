import UIKit

// The small UIKit pieces of the keyboard. UIKit (not SwiftUI) on purpose: a keyboard extension has a tight memory
// limit, and key tracking, hold-to-repeat and popups are simpler and cheaper with plain views.

enum KeyboardColors {
  /// Letter keys: white in light mode, a lifted translucent grey in dark mode (the system keyboard's look).
  static let key = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.30) : .white }
  /// Function keys (shift, delete, 123, return, globe).
  static let special = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.18) : UIColor(red: 0.675, green: 0.702, blue: 0.737, alpha: 1) }
  static let keyPressed = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.45) : UIColor(red: 0.675, green: 0.702, blue: 0.737, alpha: 1) }
  static let text = UIColor { $0.userInterfaceStyle == .dark ? .white : UIColor(red: 0.063, green: 0.094, blue: 0.153, alpha: 1) }
  static let blue = UIColor(red: 0.059, green: 0.357, blue: 1, alpha: 1)           // #0F5BFF
  static let blueWash = UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.435, green: 0.612, blue: 1, alpha: 0.22) : UIColor(red: 0.059, green: 0.357, blue: 1, alpha: 0.12) }
  static let danger = UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.95, green: 0.45, blue: 0.37, alpha: 1) : UIColor(red: 0.74, green: 0.16, blue: 0.08, alpha: 1) }
  static let green = UIColor(red: 0.027, green: 0.796, blue: 0.431, alpha: 1)
  static let secondary = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.6) : UIColor(red: 0.294, green: 0.333, blue: 0.388, alpha: 1) }
}

/// The input view: the system keyboard material behind our keys, and input clicks (`playInputClick`) allowed.
final class KeyboardRootView: UIInputView, UIInputViewAudioFeedback {
  var onLayout: (() -> Void)?
  var enableInputClicksWhenVisible: Bool { true }
  init() {
    super.init(frame: .zero, inputViewStyle: .keyboard)
    allowsSelfSizing = true
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
  override func layoutSubviews() { super.layoutSubviews(); onLayout?() }
}

enum KeyKind: Equatable {
  case letter(String)   // also digits and punctuation: the title is what gets typed
  case shift, delete, space, returnKey, globe
  case mode(String)     // "123", "ABC", "#+=", "123"
}

/// One key. Reports touch down / up / drag through closures; the controller decides what each does.
final class KeyButton: UIControl {
  let kind: KeyKind
  var onDown: ((KeyButton) -> Void)?
  var onUp: ((KeyButton, Bool) -> Void)?       // inside?
  var onDrag: ((KeyButton, CGFloat) -> Void)?  // horizontal movement since the last call (space bar cursor)
  private let label = UILabel()
  private let icon = UIImageView()
  private var lastX: CGFloat = 0
  private var dragged = false
  var isAccent = false { didSet { refresh() } }
  var isSpecial: Bool { if case .letter = kind { return false }; if case .space = kind { return false }; return true }
  /// Shift: filled when on.
  var isOn = false { didSet { refresh() } }

  init(kind: KeyKind) {
    self.kind = kind
    super.init(frame: .zero)
    layer.cornerRadius = 5
    layer.cornerCurve = .continuous
    layer.shadowColor = UIColor.black.cgColor
    layer.shadowOpacity = 0.28
    layer.shadowRadius = 0
    layer.shadowOffset = CGSize(width: 0, height: 1)
    label.textAlignment = .center
    label.textColor = KeyboardColors.text
    label.isUserInteractionEnabled = false
    icon.contentMode = .scaleAspectFit
    icon.tintColor = KeyboardColors.text
    icon.isUserInteractionEnabled = false
    addSubview(label); addSubview(icon)
    isExclusiveTouch = false
    refresh()
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

  func setTitle(_ t: String, size: CGFloat = 22, weight: UIFont.Weight = .regular) {
    label.text = t
    label.font = .systemFont(ofSize: size, weight: weight)
    icon.image = nil
    accessibilityLabel = t
  }

  func setSymbol(_ name: String, size: CGFloat = 18, label a11y: String) {
    icon.image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .regular))
    label.text = nil
    accessibilityLabel = a11y
  }

  override var isHighlighted: Bool { didSet { refresh() } }

  private func refresh() {
    let base: UIColor
    if isAccent { base = isHighlighted ? KeyboardColors.blue.withAlphaComponent(0.8) : KeyboardColors.blue }
    else if isOn { base = KeyboardColors.key }
    else if isSpecial { base = isHighlighted ? KeyboardColors.key : KeyboardColors.special }
    else { base = isHighlighted ? KeyboardColors.keyPressed : KeyboardColors.key }
    backgroundColor = base
    let fg: UIColor = isAccent ? .white : KeyboardColors.text
    label.textColor = fg
    icon.tintColor = fg
    isAccessibilityElement = true
    accessibilityTraits = .keyboardKey
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    label.frame = bounds
    icon.frame = bounds.insetBy(dx: 4, dy: 4)
  }

  // MARK: tracking

  override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
    lastX = touch.location(in: self).x
    dragged = false
    isHighlighted = true
    onDown?(self)
    return true
  }

  override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
    let x = touch.location(in: self).x
    if onDrag != nil, abs(x - lastX) > 0 {
      if !dragged && abs(x - lastX) < 8 { return true }
      dragged = true
      onDrag?(self, x - lastX)
      lastX = x
    }
    return true
  }

  override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
    isHighlighted = false
    let inside = touch.map { bounds.insetBy(dx: -6, dy: -6).contains($0.location(in: self)) } ?? false
    onUp?(self, inside && !dragged)
  }

  override func cancelTracking(with event: UIEvent?) {
    isHighlighted = false
    onUp?(self, false)
  }

  /// Wider than it looks, so a tap between two keys still lands on one (the gap is dead space otherwise).
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    bounds.insetBy(dx: -3, dy: -5).contains(point)
  }
}

/// The big letter that shows above a pressed key.
final class KeyPopup: UIView {
  private let label = UILabel()
  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = KeyboardColors.key.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
    layer.cornerRadius = 8
    layer.cornerCurve = .continuous
    layer.shadowColor = UIColor.black.cgColor
    layer.shadowOpacity = 0.3
    layer.shadowRadius = 3
    layer.shadowOffset = CGSize(width: 0, height: 1)
    label.font = .systemFont(ofSize: 34, weight: .regular)
    label.textAlignment = .center
    label.textColor = UIColor(red: 0.063, green: 0.094, blue: 0.153, alpha: 1)
    addSubview(label)
    isUserInteractionEnabled = false
    isHidden = true
  }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

  func show(_ text: String, above key: UIView, in parent: UIView) {
    label.text = text
    let kf = key.convert(key.bounds, to: parent)
    let w = max(kf.width + 22, 52), h = kf.height + 22
    var x = kf.midX - w / 2
    x = min(max(2, x), parent.bounds.width - w - 2)
    let y = max(0, kf.minY - h - 4)
    frame = CGRect(x: x, y: y, width: w, height: h)
    label.frame = bounds
    isHidden = false
    parent.bringSubviewToFront(self)
  }

  func hide() { isHidden = true }
}

/// The live microphone level while the app records: a row of bars, newest on the right.
final class LevelStripView: UIView {
  var levels: [Float] = [] { didSet { setNeedsDisplay() } }
  var tint: UIColor = KeyboardColors.danger
  override init(frame: CGRect) { super.init(frame: frame); backgroundColor = .clear; isOpaque = false }
  @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

  override func draw(_ rect: CGRect) {
    let count = 28, gap: CGFloat = 3
    let w = (bounds.width - gap * CGFloat(count - 1)) / CGFloat(count)
    for i in 0..<count {
      let idx = levels.count - count + i
      let v = idx >= 0 && idx < levels.count ? CGFloat(levels[idx]) : 0
      let h = 3 + (bounds.height - 3) * v
      let r = CGRect(x: CGFloat(i) * (w + gap), y: (bounds.height - h) / 2, width: w, height: h)
      tint.withAlphaComponent(v > 0 ? 0.4 + 0.6 * v : 0.25).setFill()
      UIBezierPath(roundedRect: r, cornerRadius: w / 2).fill()
    }
  }
}
