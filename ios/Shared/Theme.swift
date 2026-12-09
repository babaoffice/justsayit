import SwiftUI
import UIKit

/// JustSayIt's look on iPhone: the same tokens as the Mac app's Theme.swift (Theo Design System: brand blue, green only for
/// positive accents, danger red, ink greys, white cards on a light page; a navy-ink dark adapter). Shared by the app and
/// the keyboard.
enum Theme {
  static let blue = Color(hex: 0x0F5BFF)
  static let blueHover = Color(hex: 0x0740FA)
  static let blueText = Color(light: 0x0F5BFF, dark: 0x6F9CFF)
  static let blueWash = Color(light: 0x0F5BFF, dark: 0x6F9CFF, lightAlpha: 0.09, darkAlpha: 0.18)
  static let blueWashStrong = Color(light: 0x0F5BFF, dark: 0x6F9CFF, lightAlpha: 0.16, darkAlpha: 0.30)

  static let green = Color(hex: 0x07CB6E)
  static let greenText = Color(light: 0x036839, dark: 0x3DDC8A)
  static let danger = Color(light: 0xBD2914, dark: 0xF2735F)
  static let dangerWash = Color(light: 0xBD2914, dark: 0xF2735F, lightAlpha: 0.09, darkAlpha: 0.18)

  static let ink = Color(light: 0x101827, dark: 0xECEFF5)
  static let ink2 = Color(light: 0x4B5563, dark: 0xA9B1C2)
  static let ink3 = Color(light: 0x6B7280, dark: 0x7D8699)

  static let page = Color(light: 0xF7F7F7, dark: 0x0E121B)
  static let card = Color(light: 0xFFFFFF, dark: 0x171C28)
  static let border = Color(light: 0x101827, dark: 0xFFFFFF, lightAlpha: 0.09, darkAlpha: 0.10)
  static let divider = Color(light: 0x101827, dark: 0xFFFFFF, lightAlpha: 0.06, darkAlpha: 0.07)
  static let field = Color(light: 0x101827, dark: 0xFFFFFF, lightAlpha: 0.05, darkAlpha: 0.07)
  static let shadow = Color(light: 0x101827, dark: 0x000000, lightAlpha: 0.08, darkAlpha: 0.35)

  /// The keyboard's own surfaces: a key is a white card, the tray behind it a light grey.
  static let keyboardTray = Color(light: 0xD3D6DC, dark: 0x1A1E2A)
  static let key = Color(light: 0xFFFFFF, dark: 0x3A4152)
  static let keyDark = Color(light: 0xAEB3BD, dark: 0x262B38)

  /// Sora if it is installed (the Mac app does the same), else SF Pro.
  static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
    Font.system(size: size, weight: weight)
  }

  static let feedback = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.18)
  static let panel = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.28)
}

extension Color {
  init(hex: UInt32, alpha: Double = 1) {
    self.init(.sRGB, red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
              blue: Double(hex & 255) / 255, opacity: alpha)
  }

  /// A colour that follows light / dark mode.
  init(light: UInt32, dark: UInt32, lightAlpha: Double = 1, darkAlpha: Double = 1) {
    self.init(uiColor: UIColor { trait in
      let isDark = trait.userInterfaceStyle == .dark
      let hex = isDark ? dark : light
      return UIColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                     blue: CGFloat(hex & 255) / 255, alpha: isDark ? darkAlpha : lightAlpha)
    })
  }
}

/// A white card: 16 pt radius, 1 pt border, a small soft shadow.
struct CardStyle: ViewModifier {
  var padding: CGFloat = 16
  func body(content: Content) -> some View {
    content
      .padding(padding)
      .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
      .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.border, lineWidth: 1))
      .shadow(color: Theme.shadow, radius: 6, x: 0, y: 2)
  }
}

extension View {
  func card(padding: CGFloat = 16) -> some View { modifier(CardStyle(padding: padding)) }
}

/// A small pill button (Copy, Share, Insert): blue wash, or solid blue when `filled`.
struct PillButtonStyle: ButtonStyle {
  var filled = false
  var danger = false
  @Environment(\.isEnabled) private var enabled

  func makeBody(configuration: Configuration) -> some View {
    let fg: Color = filled ? .white : (danger ? Theme.danger : Theme.blueText)
    let bg: Color = filled ? (danger ? Theme.danger : Theme.blue) : (danger ? Theme.dangerWash : Theme.blueWash)
    return configuration.label
      .font(Theme.font(15, .semibold))
      .foregroundStyle(fg)
      .padding(.horizontal, 14)
      .frame(minHeight: 36)
      .background(Capsule(style: .continuous).fill(bg))
      .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.4)
      .scaleEffect(configuration.isPressed ? 0.98 : 1)
      .animation(Theme.feedback, value: configuration.isPressed)
  }
}

/// The app mark (concept A "wave to caret"): a blue squircle, four white wave bars and a green I-beam caret.
/// Ported from the Mac app's LogoMark, drawn with shapes so it stays sharp at any size.
struct LogoMark: View {
  var size: CGFloat = 28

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
      ForEach(0..<4, id: \.self) { i in
        let b = Self.bars[i]
        Capsule(style: .continuous)
          .fill(.white)
          .frame(width: Self.barWidth * u, height: b.h * u)
          .offset(x: b.x * u, y: b.y * u)
      }
      Group {
        Capsule(style: .continuous).fill(Color(hex: 0x07CB6E))
          .frame(width: 124 / 824 * u, height: 40 / 824 * u).offset(x: 573 / 824 * u, y: 190 / 824 * u)
        RoundedRectangle(cornerRadius: 10 / 824 * u, style: .continuous).fill(Color(hex: 0x07CB6E))
          .frame(width: 44 / 824 * u, height: 424 / 824 * u).offset(x: 613 / 824 * u, y: 200 / 824 * u)
        Capsule(style: .continuous).fill(Color(hex: 0x07CB6E))
          .frame(width: 124 / 824 * u, height: 40 / 824 * u).offset(x: 573 / 824 * u, y: 594 / 824 * u)
      }
    }
    .frame(width: u, height: u)
    .accessibilityHidden(true)
  }
}

/// Scrolling level bars (the Mac overlay's idea): the newest level on the right, silence is a flat line.
struct LevelBars: View {
  var levels: [Float]
  var tint: Color = Theme.blue
  var count = 32

  var body: some View {
    HStack(alignment: .center, spacing: 3) {
      ForEach(0..<count, id: \.self) { i in
        let idx = levels.count - count + i
        let v = idx >= 0 && idx < levels.count ? CGFloat(levels[idx]) : 0
        Capsule(style: .continuous)
          .fill(tint.opacity(v > 0 ? 0.35 + 0.65 * v : 0.25))
          .frame(width: 4, height: 4 + 40 * v)
      }
    }
    .frame(height: 48)
    .animation(.linear(duration: 0.05), value: levels.count)
    .accessibilityHidden(true)
  }
}
