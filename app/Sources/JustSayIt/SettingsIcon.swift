import SwiftUI

/// Colour of a `SettingsIcon` tile. Blue is the default; danger only for things that delete or reset.
enum IconTint {
  case blue, danger, neutral

  var foreground: Color {
    switch self {
    case .blue: return Theme.blueText
    case .danger: return Theme.danger
    case .neutral: return Theme.ink2
    }
  }
  var background: Color {
    switch self {
    case .blue: return Theme.blueWash
    case .danger: return Theme.dangerWash
    case .neutral: return Theme.hover
    }
  }
}

/// A small rounded tile with an SF Symbol in it: the leading icon of a card or section header.
/// The symbol bounces once the first time it appears (once per symbol and title per launch) and again when the pointer
/// moves over it, or when the header it belongs to is hovered (`pulse`). Skipped with Reduce Motion.
struct SettingsIcon: View {
  let symbol: String
  var tint: IconTint = .blue
  var size: CGFloat = 28
  /// A parent bumps this to bounce the symbol (hover over the whole header).
  var pulse = 0
  /// Names the first-appearance bounce; the same name bounces only once per launch.
  var introKey: String?
  @State private var tick = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private static var introduced = Set<String>()

  var body: some View {
    Image(systemName: symbol)
      .font(.system(size: size * 0.46, weight: .semibold))
      .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? 0 : tick + pulse)
      .foregroundStyle(tint.foreground)
      .frame(width: size, height: size)
      .background(RoundedRectangle(cornerRadius: size * 0.3, style: .continuous).fill(tint.background))
      .onHover { if $0 { tick += 1 } }
      .onAppear {
        let key = introKey ?? symbol
        guard !reduceMotion, Self.introduced.insert(key).inserted else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { tick += 1 }
      }
      .accessibilityHidden(true)
  }
}

/// The title (and optional explanation) of a card or one row inside it, with its `SettingsIcon` on the left.
/// Put the control after it in the same `HStack` (with a `Spacer`), as the plain title blocks were before.
struct SectionHeader: View {
  let symbol: String
  let title: String
  var detail: String?
  var tint: IconTint = .blue
  var titleRole: Theme.Role = .body
  var detailColor: Color = Theme.ink2
  @State private var pulse = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    HStack(alignment: detail == nil ? .center : .top, spacing: 12) {
      SettingsIcon(symbol: symbol, tint: tint, pulse: reduceMotion ? 0 : pulse, introKey: symbol + title)
      VStack(alignment: .leading, spacing: 2) {
        Text(title).textRole(titleRole, weight: .semibold)
        if let detail {
          Text(detail)
            .textRole(.support, color: detailColor)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .contentShape(Rectangle())
    .onHover { if $0 { pulse += 1 } }
  }
}
