import SwiftUI

// The three plan cards at the top of the Plan page: Free, Your key and Cloud (recommended). Each has an icon and name, one
// short line, three short benefits, the price and one button: "Current plan", "Upgrade" (or "Renew") or "Switch".
// When the window is too narrow they stack.

/// What a card's button does.
enum PlanCardAction: Equatable {
  /// The plan this person is on (disabled).
  case current
  /// Allowed, but another plan is in use: switches to it.
  case switchTo
  /// Not owned: opens the upgrade sheet.
  case upgrade
  /// Owned once, ran out: opens the upgrade sheet.
  case renew

  var title: String {
    switch self {
    case .current: "Current plan"
    case .switchTo: "Switch"
    case .upgrade: "Upgrade"
    case .renew: "Renew"
    }
  }

  /// `p`'s button, given the status and the plan really in use (`ModelConfig.effectivePlan`).
  static func of(_ p: Plan, status: PlanStatus, using: Plan) -> PlanCardAction {
    let owned: Bool
    switch p {
    case .local: owned = true
    case .byok: owned = status.tier == .byok || status.tier == .cloud
    case .managed: owned = status.tier == .cloud
    }
    guard owned else { return status.expiredFrom?.planMatches(p) == true ? .renew : .upgrade }
    return p == using ? .current : .switchTo
  }
}

private extension PlanTier {
  func planMatches(_ p: Plan) -> Bool { p.tier == self }
}

struct PlanCardsRow: View {
  @ObservedObject var config: ModelConfig
  @ObservedObject private var entitlements: Entitlements
  /// Opens the upgrade sheet on this plan.
  let onUpgrade: (Plan) -> Void

  init(config: ModelConfig, onUpgrade: @escaping (Plan) -> Void) {
    self.config = config
    self.entitlements = config.entitlements
    self.onUpgrade = onUpgrade
  }

  var body: some View {
    let status = entitlements.planStatus
    let using = config.effectivePlan
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .top, spacing: 12) {
        ForEach(Plan.allCases) { p in card(p, status: status, using: using, wide: true) }
      }
      .fixedSize(horizontal: false, vertical: true)   // all three as tall as the tallest
      VStack(spacing: 12) {
        ForEach(Plan.allCases) { p in card(p, status: status, using: using, wide: false) }
      }
    }
    .padding(.top, 10)   // room for the "Recommended" tag that sits on the top edge
  }

  private func card(_ p: Plan, status: PlanStatus, using: Plan, wide: Bool) -> some View {
    let action = PlanCardAction.of(p, status: status, using: using)
    return PlanCard(plan: p, action: action) {
      switch action {
      case .current: break
      case .switchTo: config.plan = p
      case .upgrade, .renew: onUpgrade(p)
      }
    }
    .frame(minWidth: wide ? 168 : nil, maxWidth: .infinity, maxHeight: wide ? .infinity : nil)
  }
}

struct PlanCard: View {
  let plan: Plan
  let action: PlanCardAction
  let perform: () -> Void

  private var current: Bool { action == .current }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 8) {
        SettingsIcon(symbol: plan.symbol, tint: current || plan == .managed ? .blue : .neutral, introKey: "plan-" + plan.rawValue)
        Text(plan.shortName).font(Theme.font(16, .semibold)).foregroundStyle(Theme.ink)
        Spacer(minLength: 0)
      }

      Text(PlanCopy.line(plan))
        .textRole(.support, color: Theme.ink2)
        .fixedSize(horizontal: false, vertical: true)

      VStack(alignment: .leading, spacing: 0) {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
          Text(PlanCopy.headlinePrice(plan, yearly: true)).font(Theme.font(26, .bold)).foregroundStyle(Theme.ink)
          if plan != .local { Text("/mo").textRole(.support, color: Theme.ink3, weight: .medium) }
        }
        Text(PlanCopy.priceNote(plan, yearly: true)).font(Theme.font(11)).foregroundStyle(Theme.ink3)
      }

      ThemeDivider()

      VStack(alignment: .leading, spacing: 8) {
        ForEach(Array(PlanCopy.benefits(plan).enumerated()), id: \.offset) { _, b in
          HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.green)
            Text(b.1).textRole(.support, color: Theme.ink).fixedSize(horizontal: false, vertical: true)
          }
        }
      }

      Spacer(minLength: 4)
      Button(action: perform) { Text(action.title).frame(maxWidth: .infinity) }
        .buttonStyle(PlanButtonStyle(action: action, recommended: plan == .managed))
        .disabled(current)
        .accessibilityLabel("\(action.title), \(plan.shortName)")
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .card(padding: 16, lift: !current)
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.blue, lineWidth: 2).opacity(current ? 1 : 0))
    .overlay(alignment: .top) {
      if plan == .managed {
        Text("Recommended")
          .font(Theme.font(10.5, .semibold))
          .foregroundStyle(.white)
          .padding(.horizontal, 10)
          .frame(height: 20)
          .background(Capsule(style: .continuous).fill(PlanStyle.gradient))
          .offset(y: -10)
      }
    }
    .accessibilityElement(children: .contain)
  }
}

/// The card's one button, full width: filled blue for Upgrade / Renew, a soft wash for Switch, flat when it is the current plan.
private struct PlanButtonStyle: ButtonStyle {
  let action: PlanCardAction
  let recommended: Bool

  func makeBody(configuration: Configuration) -> some View {
    Inner(configuration: configuration, action: action, recommended: recommended)
  }

  private struct Inner: View {
    let configuration: ButtonStyleConfiguration
    let action: PlanCardAction
    let recommended: Bool
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var filled: Bool { (action == .upgrade || action == .renew) && recommended }

    var body: some View {
      configuration.label
        .textRole(.support, color: fg, weight: .semibold)
        .frame(minHeight: 34)
        .background {
          RoundedRectangle(cornerRadius: 9, style: .continuous).fill(bg)
        }
        .overlay {
          if action == .current { RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Theme.border, lineWidth: 1) }
        }
        .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
        .animation(reduceMotion ? nil : Theme.press, value: configuration.isPressed)
        .animation(reduceMotion ? nil : Theme.feedback, value: hovering)
        .onHover { hovering = $0 }
    }

    private var fg: Color {
      switch action {
      case .current: Theme.ink3
      default: filled ? .white : Theme.blueText
      }
    }
    private var bg: AnyShapeStyle {
      if action == .current { return AnyShapeStyle(Color.clear) }
      if filled { return hovering ? AnyShapeStyle(Theme.blueHover) : AnyShapeStyle(PlanStyle.gradient) }
      return AnyShapeStyle(hovering ? Theme.blueWashStrong : Theme.blueWash)
    }
  }
}
