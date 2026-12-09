import SwiftUI

// The three plan cards on the Models page: an icon label, a headline, a small animated diagram
// (you speak -> where it is recognised), the privacy line and the cost line.

private struct DiagramsActiveKey: EnvironmentKey { static let defaultValue = true }

extension EnvironmentValues {
  /// False while the window is hidden or covered: the diagram animations stop.
  var diagramsActive: Bool {
    get { self[DiagramsActiveKey.self] }
    set { self[DiagramsActiveKey.self] = newValue }
  }
}

/// The dark tile of the diagram (the destination). Dark in both appearances, a little lighter on the dark page.
private let diagramDark = Color(light: 0x101827, dark: 0x2B3347)

/// Three cards in a row, one per plan: On this Mac (Free), Your key and JustSayIt Cloud (recommended). When the window is
/// too narrow they stack.
struct ModeCardsRow: View {
  @ObservedObject var config: ModelConfig
  @ObservedObject private var entitlements: Entitlements
  /// Called instead of switching when "Your key" is picked without the unlock: the page shows the paywall sheet.
  /// JustSayIt Cloud is different: it can be picked without a licence, and its settings card is the paywall.
  let onLocked: () -> Void
  @State private var width: CGFloat = 1000

  init(config: ModelConfig, onLocked: @escaping () -> Void = {}) {
    self.config = config
    self.entitlements = config.entitlements
    self.onLocked = onLocked
  }

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .top, spacing: 12) {
        ForEach(Plan.allCases) { p in card(p, wide: true) }
      }
      .fixedSize(horizontal: false, vertical: true)   // all three as tall as the tallest
      VStack(spacing: 12) {
        ForEach(Plan.allCases) { p in card(p, wide: false) }
      }
    }
    .background(GeometryReader { g in
      Color.clear
        .onAppear { width = g.size.width }
        .onChange(of: g.size.width) { _, w in width = w }
    })
  }

  private func card(_ p: Plan, wide: Bool) -> some View {
    let locked: Bool
    switch p {
    case .local: locked = false
    case .byok: locked = !entitlements.hasBYOK
    case .managed: locked = !entitlements.hasCloud
    }
    // Narrow columns wrap the headline to two lines: reserve them so the three diagrams line up.
    return ModeCard(plan: p, sub: config.byokMode, selected: config.plan == p, locked: locked, reserveHeadline: wide && width < 780) {
      guard config.plan != p else { return }
      if locked && p == .byok { onLocked(); return }
      config.plan = p
    }
    .frame(minWidth: wide ? 210 : nil, idealWidth: wide ? 210 : nil, maxWidth: .infinity, maxHeight: wide ? .infinity : nil)
  }
}

struct ModeCard: View {
  let plan: Plan
  /// The choice under "Your key" (Cloud API / Your server): changes the diagram and the lines of that card.
  let sub: RecognitionMode
  let selected: Bool
  /// Needs a licence this copy does not have (shows a small lock).
  var locked = false
  /// Reserve two lines for the headline so the diagrams of cards side by side line up.
  let reserveHeadline: Bool
  let action: () -> Void
  @State private var bounce = 0
  @State private var hovering = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Button(action: action) {
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 6) {
          Image(systemName: plan.symbol(sub: sub))
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(selected ? Theme.blueText : Theme.ink2)
          Text(plan.title).textRole(.support, color: selected ? Theme.blueText : Theme.ink2, weight: .semibold)
          if locked {
            Image(systemName: "lock.fill").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.ink3)
          }
          Spacer(minLength: 4)
          if selected {
            Text("Selected")
              .font(Theme.font(11, .semibold))
              .foregroundStyle(.white)
              .padding(.horizontal, 8)
              .frame(height: 20)
              .background(Capsule(style: .continuous).fill(Theme.blue))
              .transition(.scale(scale: 0.85).combined(with: .opacity))
          }
        }
        .frame(height: 20)

        HStack(spacing: 6) {
          Text(plan.badge)
            .font(Theme.font(11, .semibold))
            .foregroundStyle(plan == .local ? Theme.green : Theme.blueText)
            .padding(.horizontal, 8)
            .frame(height: 20)
            .background(Capsule(style: .continuous).fill((plan == .local ? Theme.green : Theme.blue).opacity(0.12)))
            .fixedSize()
          if plan == .managed {
            Text("Recommended")
              .font(Theme.font(11, .semibold))
              .foregroundStyle(.white)
              .padding(.horizontal, 8)
              .frame(height: 20)
              .background(Capsule(style: .continuous).fill(Theme.blue))
              .fixedSize()
          }
        }

        Text(plan.headline)
          .font(Theme.font(18, .semibold))
          .foregroundStyle(Theme.ink)
          .multilineTextAlignment(.leading)
          .fixedSize(horizontal: false, vertical: true)
          .frame(minHeight: reserveHeadline ? 46 : 0, alignment: .topLeading)

        ModeDiagram(plan: plan, sub: sub, bounce: bounce)

        HStack(alignment: .top, spacing: 7) {
          Image(systemName: "checkmark.shield.fill")
            .font(.system(size: 13))
            .foregroundStyle(Theme.green)
            .padding(.top, 1)
          Text(plan.privacyLine(sub: sub))
            .textRole(.support, color: Theme.ink)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 0)
        ThemeDivider()
        HStack(alignment: .top, spacing: 7) {
          Image(systemName: "tag")
            .font(.system(size: 12))
            .foregroundStyle(Theme.ink3)
            .padding(.top, 1)
          Text(plan.costLine(sub: sub))
            .textRole(.support, color: Theme.ink2)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .card(padding: 16, lift: !selected)
      .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
        .stroke(Theme.blue, lineWidth: 2).opacity(selected ? 1 : 0))
      .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
    .buttonStyle(PressScaleStyle())
    .animation(reduceMotion ? nil : Theme.selection, value: selected)
    .onChange(of: selected) { _, now in if now { bounce += 1 } }
    .accessibilityLabel("\(plan.title), \(plan.badge). \(plan.headline)" + (plan == .managed ? ". Recommended" : ""))
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

// MARK: - the diagram

/// "You speak" (a mic tile) -> dots travel along a dotted line -> a dark tile for where the speech is recognised.
/// The dashed box is "Your Mac": the destination is inside it for On this Mac, outside for the other plans.
/// The mic pulses gently; the dots move; the destination icon bounces when the card becomes selected.
/// Static with Reduce Motion, and paused while the window is hidden.
struct ModeDiagram: View {
  let plan: Plan
  /// The choice under "Your key": picks Provider or Your server as the destination.
  let sub: RecognitionMode
  /// Bumped when the card becomes selected: the destination icon bounces.
  let bounce: Int
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.diagramsActive) private var active

  private var destCaption: String { plan.destination(sub: sub) }

  var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion || !active)) { ctx in
      let t = reduceMotion ? 0 : ctx.date.timeIntervalSinceReferenceDate
      HStack(alignment: .top, spacing: 0) {
        if plan == .local {
          DashedBox(label: "Your Mac") {
            HStack(alignment: .top, spacing: 0) {
              micTile(t)
              TravelLine(t: t)
              destTile
            }
          }
          .frame(maxWidth: .infinity)
        } else {
          DashedBox(label: "Your Mac") { micTile(t) }
          // Outside the box: lowered by the box's label row so the line meets the tile centres.
          TravelLine(t: t).padding(.top, DashedBox<EmptyView>.topInset)
          destTile.padding(.top, DashedBox<EmptyView>.topInset)
        }
      }
      .frame(maxWidth: .infinity)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 12)
    .frame(maxWidth: 460)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.field))
    .accessibilityHidden(true)
  }

  private func micTile(_ t: Double) -> some View {
    let period = 1.7
    let phase = (t / period).truncatingRemainder(dividingBy: 1)
    let breathe = 1 + 0.035 * sin(t * 2 * .pi / period)
    return TileColumn(caption: "You speak") {
      ZStack {
        RoundedRectangle(cornerRadius: 11, style: .continuous)
          .stroke(Theme.blue.opacity(reduceMotion ? 0 : 0.4 * (1 - phase)), lineWidth: 1.5)
          .scaleEffect(1 + 0.45 * phase)
        RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Theme.card)
        RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Theme.border, lineWidth: 1)
        Image(systemName: "mic.fill")
          .font(.system(size: 16, weight: .semibold))
          .foregroundStyle(Theme.blueText)
      }
      .frame(width: 40, height: 40)
      .shadow(color: Theme.shadow, radius: 3, x: 0, y: 1)
      .scaleEffect(breathe)
    }
  }

  private var destTile: some View {
    TileColumn(caption: destCaption) {
      RoundedRectangle(cornerRadius: 11, style: .continuous)
        .fill(diagramDark)
        .frame(width: 40, height: 40)
        .overlay {
          Image(systemName: plan.symbol(sub: sub))
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(.white)
            .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? 0 : bounce)
        }
        .shadow(color: Theme.shadow, radius: 3, x: 0, y: 1)
    }
  }
}

/// A 40 pt tile with its small caption under it.
private struct TileColumn<Tile: View>: View {
  let caption: String
  @ViewBuilder var tile: Tile
  var body: some View {
    VStack(spacing: 6) {
      tile.frame(height: 40)
      Text(caption)
        .font(Theme.font(10.5, .medium))
        .foregroundStyle(Theme.ink3)
        .lineLimit(1)
        .fixedSize()
    }
    .frame(width: 58)
  }
}

/// The dashed "Your Mac" outline with its label in the top-left corner.
private struct DashedBox<Content: View>: View {
  let label: String
  @ViewBuilder var content: Content
  /// Space above the content: the label row.
  static var topInset: CGFloat { 22 }
  var body: some View {
    content
      .padding(.top, Self.topInset)
      .padding(.bottom, 8)
      .padding(.horizontal, 10)
      .overlay(alignment: .topLeading) {
        Text(label)
          .font(Theme.font(10.5, .semibold))
          .foregroundStyle(Theme.ink3)
          .padding(.top, 6)
          .padding(.leading, 10)
      }
      .overlay(
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .strokeBorder(Theme.ink3.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
      )
  }
}

/// A dotted line with blue dots that travel from the left end to the right end, fading in and out.
private struct TravelLine: View {
  let t: Double

  var body: some View {
    Canvas { ctx, size in
      let y = size.height / 2
      var x: CGFloat = 5
      while x < size.width - 4 {
        ctx.fill(Path(ellipseIn: CGRect(x: x - 1.1, y: y - 1.1, width: 2.2, height: 2.2)), with: .color(Theme.ink3.opacity(0.6)))
        x += 6
      }
      let span = size.width - 10
      for i in 0..<3 {
        let p = (t * 0.42 + Double(i) / 3).truncatingRemainder(dividingBy: 1)
        let fade = sin(p * .pi)
        let px = 5 + CGFloat(p) * span
        ctx.fill(Path(ellipseIn: CGRect(x: px - 6, y: y - 6, width: 12, height: 12)), with: .color(Theme.blue.opacity(0.14 * fade)))
        ctx.fill(Path(ellipseIn: CGRect(x: px - 3.2, y: y - 3.2, width: 6.4, height: 6.4)), with: .color(Theme.blue.opacity(0.25 + 0.75 * fade)))
      }
    }
    .frame(minWidth: 22, maxWidth: .infinity)
    .frame(height: 40)   // the tile height, so the line sits at the tile centres
  }
}
