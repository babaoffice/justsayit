import AppKit
import SwiftUI

/// JustSayIt's look, taken from the Theo Design System (light draft tokens, plus a dark adapter of our own).
/// Shared by the main window and the overlay: colours, type roles, motion timings and a few small styles.
///
/// Rules (Theo `foundations.md` / `motion.md`): brand blue is primary, selected and the heatmap scale; green only for
/// positive accents (Ready dot, "Copied"); danger red for destructive things. Motion answers real input or state
/// only (180 to 320 ms), and every animation is skipped with Reduce Motion.
enum Theme {
  // MARK: colours (light value, dark value)

  /// #0F5BFF, the same in both appearances.
  static let blue = Color(hex: 0x0F5BFF)
  /// Hover / pressed #0740FA.
  static let blueHover = Color(hex: 0x0740FA)
  /// Blue used as text or an icon on the page: brighter in dark mode so it stays readable.
  static let blueText = Color(light: 0x0F5BFF, dark: 0x6F9CFF)
  /// Selected / active tint behind blue things.
  static let blueWash = Color(light: 0x0F5BFF, dark: 0x6F9CFF, lightAlpha: 0.09, darkAlpha: 0.18)
  static let blueWashStrong = Color(light: 0x0F5BFF, dark: 0x6F9CFF, lightAlpha: 0.16, darkAlpha: 0.30)

  /// #07CB6E: only for positive accents (Ready dot, the "Copied" tick).
  static let green = Color(hex: 0x07CB6E)
  static let greenText = Color(light: 0x036839, dark: 0x3DDC8A)
  /// #BD2914 (dark mode: lighter, for text on navy).
  static let danger = Color(light: 0xBD2914, dark: 0xF2735F)
  static let dangerWash = Color(light: 0xBD2914, dark: 0xF2735F, lightAlpha: 0.09, darkAlpha: 0.18)

  /// Main text #101827 and secondary #4B5563 (dark: soft white and a cool grey).
  static let ink = Color(light: 0x101827, dark: 0xECEFF5)
  static let ink2 = Color(light: 0x4B5563, dark: 0xA9B1C2)
  static let ink3 = Color(light: 0x6B7280, dark: 0x7D8699)

  /// Window background #F7F7F7, cards #FFFFFF (dark: deep navy-ink surfaces).
  static let page = Color(light: 0xF7F7F7, dark: 0x0E121B)
  static let sidebar = Color(light: 0xEFF0F3, dark: 0x0A0D14)
  static let card = Color(light: 0xFFFFFF, dark: 0x171C28)
  static let cardHover = Color(light: 0xFAFBFC, dark: 0x1B2130)
  /// 1 px border: the default separation.
  static let border = Color(light: 0x101827, dark: 0xFFFFFF, lightAlpha: 0.09, darkAlpha: 0.10)
  static let divider = Color(light: 0x101827, dark: 0xFFFFFF, lightAlpha: 0.06, darkAlpha: 0.07)
  static let hover = Color(light: 0x101827, dark: 0xFFFFFF, lightAlpha: 0.045, darkAlpha: 0.06)
  static let field = Color(light: 0x101827, dark: 0xFFFFFF, lightAlpha: 0.05, darkAlpha: 0.07)
  static let shadow = Color(light: 0x101827, dark: 0x000000, lightAlpha: 0.06, darkAlpha: 0.35)

  /// Heatmap: empty cell, then four steps from light blue tint to #0F5BFF.
  static let heatEmpty = Color(light: 0x101827, dark: 0xFFFFFF, lightAlpha: 0.06, darkAlpha: 0.07)
  static func heat(_ level: Int) -> Color {
    switch level {
    case 1: return Color(light: 0xCFDDFF, dark: 0x1D3578)
    case 2: return Color(light: 0x93B4FF, dark: 0x2450B8)
    case 3: return Color(light: 0x5589FF, dark: 0x2F6BEA)
    case 4: return Color(light: 0x0F5BFF, dark: 0x5C93FF)
    default: return heatEmpty
    }
  }

  // MARK: type (Theo: 28/36, 18/28, 14/22, 12/18; Sora if installed, else SF Pro)

  /// True when the Sora family is installed on this Mac.
  static let soraInstalled: Bool = NSFontManager.shared.availableFontFamilies.contains("Sora")

  static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
    soraInstalled ? Font.custom("Sora", size: size).weight(weight) : Font.system(size: size, weight: weight)
  }

  enum Role {
    case title, section, body, support
    var size: CGFloat { switch self { case .title: return 28; case .section: return 18; case .body: return 14; case .support: return 12 } }
    var line: CGFloat { switch self { case .title: return 36; case .section: return 28; case .body: return 22; case .support: return 18 } }
    var weight: Font.Weight { switch self { case .title: return .bold; case .section: return .semibold; default: return .regular } }
  }

  // MARK: motion (Theo: direct feedback 180 ms, panel 280 ms, cubic-bezier(.2,.8,.2,1))

  static let feedback = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.18)
  static let selection = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.22)
  static let panel = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.28)
  static let press = Animation.easeOut(duration: 0.12)
}

// MARK: - colour helpers

extension Color {
  init(hex: UInt32, alpha: Double = 1) {
    self.init(.sRGB, red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
              blue: Double(hex & 255) / 255, opacity: alpha)
  }

  /// A colour that follows light / dark mode (and `NSApp.appearance`).
  init(light: UInt32, dark: UInt32, lightAlpha: Double = 1, darkAlpha: Double = 1) {
    self.init(nsColor: NSColor(name: nil) { appearance in
      let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      let hex = isDark ? dark : light
      return NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                     blue: CGFloat(hex & 255) / 255, alpha: isDark ? darkAlpha : lightAlpha)
    })
  }
}

// MARK: - text roles

extension View {
  /// Font, weight and Theo line height of a role; colour optional (default ink).
  func textRole(_ role: Theme.Role, color: Color = Theme.ink, weight: Font.Weight? = nil) -> some View {
    self.font(Theme.font(role.size, weight ?? role.weight))
      .lineSpacing(max(0, role.line - role.size * 1.2))
      .foregroundStyle(color)
  }
}

// MARK: - surfaces

/// A white card: 12 px radius, 1 px border, a small soft shadow; a 1 px lift when the pointer is over it.
struct CardStyle: ViewModifier {
  var padding: CGFloat = 16
  var lift = false
  @State private var hovering = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func body(content: Content) -> some View {
    let up = lift && hovering && !reduceMotion
    return content
      .padding(padding)
      .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
      .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.border, lineWidth: 1))
      .shadow(color: Theme.shadow.opacity(up ? 1.6 : 1), radius: up ? 9 : 5, x: 0, y: up ? 4 : 1.5)
      .offset(y: up ? -1 : 0)
      .animation(reduceMotion ? nil : Theme.feedback, value: hovering)
      .onHover { if lift { hovering = $0 } }
  }
}

extension View {
  func card(padding: CGFloat = 16, lift: Bool = false) -> some View { modifier(CardStyle(padding: padding, lift: lift)) }
}

// MARK: - buttons

/// Press feedback for any button: compresses to 0.98 for about 120 ms. Draws nothing of its own.
struct PressScaleStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    PressScaleBody(configuration: configuration)
  }
  private struct PressScaleBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
      configuration.label
        .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
        .animation(reduceMotion ? nil : Theme.press, value: configuration.isPressed)
    }
  }
}

/// A small pill button: blue wash (primary) or neutral, hover tint, 1 px hover lift, 0.98 press.
struct PillButtonStyle: ButtonStyle {
  enum Kind { case primary, neutral, danger }
  var kind: Kind = .neutral
  var filled = false

  func makeBody(configuration: Configuration) -> some View {
    PillBody(configuration: configuration, kind: kind, filled: filled)
  }

  private struct PillBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: Kind
    let filled: Bool
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var fg: Color {
      if filled { return .white }
      switch kind { case .primary: return Theme.blueText; case .neutral: return Theme.ink2; case .danger: return Theme.danger }
    }
    private var bg: Color {
      if filled {
        switch kind {
        case .danger: return Theme.danger.opacity(hovering ? 0.88 : 1)
        default: return hovering ? Theme.blueHover : Theme.blue
        }
      }
      switch kind {
      case .primary: return hovering ? Theme.blueWashStrong : Theme.blueWash
      case .neutral: return hovering ? Theme.hover.opacity(1.6) : Theme.hover
      case .danger: return hovering ? Theme.dangerWash.opacity(1.5) : Theme.dangerWash
      }
    }

    var body: some View {
      configuration.label
        .textRole(.support, color: fg, weight: .medium)
        .padding(.horizontal, 10)
        .frame(minHeight: 28)
        .background(Capsule(style: .continuous).fill(bg))
        .opacity(enabled ? 1 : 0.45)
        .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
        .offset(y: hovering && !reduceMotion && enabled ? -1 : 0)
        .animation(reduceMotion ? nil : Theme.feedback, value: hovering)
        .animation(reduceMotion ? nil : Theme.press, value: configuration.isPressed)
        .onHover { hovering = $0 }
    }
  }
}

// MARK: - small shared views

/// The app mark, concept A ("wave to caret", `app/Resources/Icon/concept-a.svg`): a blue squircle, four white wave bars
/// and a green I-beam caret, drawn with shapes so it stays sharp from 28 to 40 pt and beyond.
/// Hovering makes the bars pulse once, one after the other; when `ready` turns true the caret blinks once.
/// Both are skipped with Reduce Motion.
struct LogoMark: View {
  var size: CGFloat = 28
  /// True once dictation works (the engine is Ready).
  var ready = false
  @State private var hovering = false
  @State private var pulse = false
  @State private var blink = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  // Geometry from the SVG: a 1024 canvas, the body spans 100...924 (824 wide). Values below are fractions of the body.
  private static let bars: [(x: CGFloat, y: CGFloat, h: CGFloat)] = [
    (139, 327, 170), (251, 247, 330), (363, 167, 490), (475, 267, 290),
  ].map { ($0.0 / 824, $0.1 / 824, $0.2 / 824) }
  private static let barWidth: CGFloat = 72 / 824

  var body: some View {
    let u = size
    return ZStack(alignment: .topLeading) {
      RoundedRectangle(cornerRadius: u * 0.32, style: .continuous)
        .fill(LinearGradient(stops: [.init(color: Color(hex: 0x3C84FF), location: 0),
                                     .init(color: Color(hex: 0x0F5BFF), location: 0.55),
                                     .init(color: Color(hex: 0x0636E0), location: 1)],
                             startPoint: UnitPoint(x: 0, y: 0), endPoint: UnitPoint(x: 0.35, y: 1)))
        .overlay(
          RoundedRectangle(cornerRadius: u * 0.32, style: .continuous)
            .fill(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0)], startPoint: .top, endPoint: .center))
        )
        .overlay(
          RoundedRectangle(cornerRadius: u * 0.32, style: .continuous)
            .strokeBorder(LinearGradient(colors: [.white.opacity(0.5), .white.opacity(0), .black.opacity(0.22)],
                                         startPoint: .top, endPoint: .bottom), lineWidth: max(0.5, u * 0.004))
        )

      ForEach(0..<4, id: \.self) { i in
        let b = Self.bars[i]
        Capsule(style: .continuous)
          .fill(.white)
          .frame(width: Self.barWidth * u, height: b.h * u)
          .scaleEffect(y: pulse ? 1.12 : 1)
          .animation(reduceMotion ? nil : .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.22).delay(Double(i) * 0.05), value: pulse)
          .offset(x: b.x * u, y: b.y * u)
          .shadow(color: Color(hex: 0x04123D).opacity(0.3), radius: u * 0.012, x: 0, y: u * 0.012)
      }

      // The caret: stem 44 wide, serifs 124 wide with round ends.
      Group {
        Capsule(style: .continuous).fill(Color(hex: 0x07CB6E))
          .frame(width: 124 / 824 * u, height: 40 / 824 * u).offset(x: 573 / 824 * u, y: 190 / 824 * u)
        RoundedRectangle(cornerRadius: 10 / 824 * u, style: .continuous).fill(Color(hex: 0x07CB6E))
          .frame(width: 44 / 824 * u, height: 424 / 824 * u).offset(x: 613 / 824 * u, y: 200 / 824 * u)
        Capsule(style: .continuous).fill(Color(hex: 0x07CB6E))
          .frame(width: 124 / 824 * u, height: 40 / 824 * u).offset(x: 573 / 824 * u, y: 594 / 824 * u)
      }
      .opacity(blink ? 0.15 : 1)
      .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: blink)
    }
    .frame(width: u, height: u)
    .shadow(color: Color(hex: 0x0A1230).opacity(0.25), radius: u * 0.07, x: 0, y: u * 0.04)
    .onHover { h in
      hovering = h
      guard h, !reduceMotion, !pulse else { return }
      pulse = true
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { pulse = false }
    }
    .onChange(of: ready) { _, now in
      guard now, !reduceMotion else { return }
      blink = true
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { blink = false }
    }
    .accessibilityHidden(true)
  }
}

/// One keycap (⌥, esc, Space).
struct ThemeKeycap: View {
  let text: String
  var body: some View {
    Text(text)
      .font(Theme.font(13, .medium))
      .foregroundStyle(Theme.ink)
      .padding(.horizontal, 9)
      .frame(minWidth: 30, minHeight: 28)
      .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.card))
      .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(Theme.border, lineWidth: 1))
      .shadow(color: Theme.shadow, radius: 0, x: 0, y: 1.5)
  }
}

/// The keycaps of a dictation key: "⌥", or "⌃" "⌥" "Space" for a custom shortcut.
struct ThemeKeycaps: View {
  let key: DictationKey
  var body: some View {
    HStack(spacing: 5) {
      switch key {
      case .modifier(let m): ThemeKeycap(text: m.symbol)
      case .custom(let code, let mods):
        ForEach(Array(mods.symbols), id: \.self) { ThemeKeycap(text: String($0)) }
        ThemeKeycap(text: DictationKey.keyName(code))
      }
    }
  }
}

/// A big number that rolls into place when it appears or changes (`numericText`), skipped with Reduce Motion.
struct CountUpText: View {
  let value: Double
  var decimals = 0
  @State private var shown: Double = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Text(Self.format(shown, decimals: decimals))
      .contentTransition(.numericText(value: shown))
      .monospacedDigit()
      .onAppear { set(value, delay: 0.12) }
      .onChange(of: value) { _, v in set(v, delay: 0) }
  }

  private func set(_ v: Double, delay: Double) {
    if reduceMotion { shown = v; return }
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
      withAnimation(.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.6)) { shown = v }
    }
  }

  static func format(_ v: Double, decimals: Int) -> String {
    let f = NumberFormatter()
    f.numberStyle = .decimal
    f.minimumFractionDigits = decimals
    f.maximumFractionDigits = decimals
    return f.string(from: NSNumber(value: v)) ?? "\(v)"
  }
}

/// A 1 px hairline (the system Divider keeps its own colour and ignores the theme).
struct ThemeDivider: View {
  var body: some View { Rectangle().fill(Theme.divider).frame(height: 1) }
}
