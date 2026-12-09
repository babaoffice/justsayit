import AppKit
import JSICore
import SwiftUI

// The upgrade sheet (the one place Buy lives), the "You're on Cloud" success sheet, and the small animated pieces they share:
// the hero waveform and the confetti. Motion is skipped with Reduce Motion. `live` false (the preview) never opens a browser.

enum PlanStyle {
  /// The app icon's blue, as a gradient: hero backgrounds, the paid chip and the big button.
  static let gradient = LinearGradient(
    stops: [.init(color: Color(hex: 0x3C84FF), location: 0), .init(color: Color(hex: 0x0F5BFF), location: 0.55),
            .init(color: Color(hex: 0x0636E0), location: 1)],
    startPoint: .topLeading, endPoint: .bottomTrailing)
  static let gold = Color(hex: 0xFFC94D)
}

// MARK: - hero

/// The blue gradient with two soft lights (a green one, the caret's colour, and a white one). Sizes itself to its container.
private struct HeroBackground: View {
  let greenOffset: CGSize
  let whiteOffset: CGSize
  /// A soft round light drawn as a radial gradient (so it is soft everywhere, with or without a blur filter).
  private func glow(_ c: Color, radius: CGFloat) -> some View {
    Circle().fill(RadialGradient(colors: [c, c.opacity(0)], center: .center, startRadius: 0, endRadius: radius / 2))
      .frame(width: radius, height: radius)
  }

  var body: some View {
    Rectangle().fill(PlanStyle.gradient)
      .overlay {
        ZStack {
          glow(Theme.green.opacity(0.42), radius: 200).offset(greenOffset)
          glow(.white.opacity(0.30), radius: 180).offset(whiteOffset)
        }
      }
      .clipped()
  }
}

/// The blue gradient banner: a mic that pulses, and a waveform that flows out of it like speech.
private struct UpgradeHero: View {
  let dismiss: (() -> Void)?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ZStack(alignment: .topLeading) {
      HeroBackground(greenOffset: CGSize(width: 190, height: 30), whiteOffset: CGSize(width: -160, height: -70))

      VStack(alignment: .leading, spacing: 16) {
        Text("Talk anywhere. Text everywhere.")
          .font(Theme.font(26, .bold))
          .foregroundStyle(.white)
          .lineLimit(1)
          .minimumScaleFactor(0.7)
          .shadow(color: Color(hex: 0x04123D).opacity(0.25), radius: 6, x: 0, y: 2)
        HStack(spacing: 14) {
          MicBadge()
          HeroWave().frame(height: 44)
        }
      }
      .padding(.horizontal, 28)
      .padding(.top, 28)

      if let dismiss {
        HStack {
          Spacer()
          Button(action: dismiss) {
            Image(systemName: "xmark")
              .font(.system(size: 11, weight: .bold))
              .foregroundStyle(.white.opacity(0.9))
              .frame(width: 26, height: 26)
              .background(Circle().fill(.white.opacity(0.18)))
          }
          .buttonStyle(PressScaleStyle())
          .accessibilityLabel("Close")
          .help("Close")
        }
        .padding(.top, 14)
        .padding(.trailing, 14)
      }
    }
    .frame(height: 146)
    .clipped()
  }
}

private struct MicBadge: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { ctx in
      let t = reduceMotion ? 0 : ctx.date.timeIntervalSinceReferenceDate
      let phase = (t / 1.7).truncatingRemainder(dividingBy: 1)
      ZStack {
        Circle().stroke(.white.opacity(reduceMotion ? 0 : 0.45 * (1 - phase)), lineWidth: 1.5).scaleEffect(1 + 0.5 * phase)
        Circle().fill(.white.opacity(0.22))
        Circle().stroke(.white.opacity(0.35), lineWidth: 1)
        Image(systemName: "mic.fill").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
      }
      .frame(width: 44, height: 44)
    }
    .accessibilityHidden(true)
  }
}

/// Bars that move like speech (the same synthetic level the preview uses) and trail away to the right.
struct HeroWave: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { ctx in
      let t = reduceMotion ? 9.4 : ctx.date.timeIntervalSinceReferenceDate
      Canvas { c, size in
        let n = 38
        let gap: CGFloat = 4
        let w = (size.width - gap * CGFloat(n - 1)) / CGFloat(n)
        for i in 0..<n {
          let level = CGFloat(SyntheticSpeech.level(at: t - Double(i) * 0.05))
          let h = max(5, level * size.height)
          let rect = CGRect(x: CGFloat(i) * (w + gap), y: (size.height - h) / 2, width: w, height: h)
          let alpha = 0.95 - 0.7 * Double(i) / Double(n)
          c.fill(Path(roundedRect: rect, cornerRadius: w / 2), with: .color(.white.opacity(alpha)))
        }
      }
    }
    .accessibilityHidden(true)
  }
}

// MARK: - upgrade sheet

struct UpgradeSheet: View {
  @ObservedObject var entitlements: Entitlements
  let center: PlanCenter
  let config: ModelConfig
  var preselect: Plan?
  var startEntering = false
  let dismiss: () -> Void

  @State private var yearly = true
  @State private var choice: Plan
  @State private var entering: Bool
  @State private var draft = ""
  @State private var error: String?
  @State private var checkoutOpened = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  init(entitlements: Entitlements, center: PlanCenter, config: ModelConfig, preselect: Plan? = nil, startEntering: Bool = false,
       startYearly: Bool = true, dismiss: @escaping () -> Void) {
    self.entitlements = entitlements
    self.center = center
    self.config = config
    self.preselect = preselect
    self.startEntering = startEntering
    self.dismiss = dismiss
    let status = entitlements.planStatus
    let wanted = preselect == .local ? nil : preselect
    _choice = State(initialValue: status.tier == .byok ? .managed : (wanted ?? status.expiredFrom.map { $0 == .byok ? Plan.byok : Plan.managed } ?? .managed))
    _entering = State(initialValue: startEntering)
    _yearly = State(initialValue: startYearly)
  }

  private var status: PlanStatus { entitlements.planStatus }
  /// The plans this person can still buy: Cloud and Your key, or just Cloud for someone on Your key.
  private var plans: [Plan] {
    switch status.tier {
    case .free: [.managed, .byok]
    case .byok: status.beta ? [.managed] : [.managed]
    case .cloud: []
    }
  }

  private var buttonTitle: String {
    if PlanCopy.trialOffered { return "Start 7-day free trial" }
    return (status.isExpired ? "Renew" : "Continue") + " · " + PlanCopy.price(choice, yearly: yearly)
  }

  var body: some View {
    VStack(spacing: 0) {
      UpgradeHero(dismiss: dismiss)
      VStack(spacing: 12) {
        if plans.isEmpty {
          Text("You're on Cloud. Nothing to upgrade.").textRole(.body, color: Theme.ink2).padding(.vertical, 24)
          Button("Done", action: dismiss).buttonStyle(PillButtonStyle(kind: .primary, filled: true)).keyboardShortcut(.defaultAction)
        } else {
          BillingToggle(yearly: $yearly)
          VStack(spacing: 10) {
            ForEach(plans) { p in
              UpgradePlanRow(plan: p, yearly: yearly, selected: choice == p, offered: plans.count > 1) {
                withAnimation(reduceMotion ? nil : Theme.selection) { choice = p }
              }
            }
          }
          buyButton
          if checkoutOpened {
            Label("Finish in your browser, then choose Open in JustSayIt.", systemImage: "arrow.up.forward.app")
              .textRole(.support, color: Theme.blueText, weight: .medium)
              .transition(.opacity)
          } else {
            Label(PlanCopy.trust, systemImage: "lock.fill")
              .textRole(.support, color: Theme.ink3)
              .labelStyle(.titleAndIcon)
          }
          licenceEntry
          footer
        }
      }
      .padding(.horizontal, 28)
      .padding(.top, 16)
      .padding(.bottom, 16)
    }
    .frame(width: 560)
    .background(Theme.page)
  }

  private var buyButton: some View {
    Button {
      if center.live { NSWorkspace.shared.open(PlanCopy.buyURL(choice, yearly: yearly)) }
      withAnimation(reduceMotion ? nil : Theme.feedback) { checkoutOpened = true }
    } label: {
      HStack(spacing: 8) {
        VStack(spacing: 1) {
          Text(buttonTitle)
          if PlanCopy.trialOffered {
            Text("then " + PlanCopy.price(choice, yearly: yearly)).font(Theme.font(11, .medium)).opacity(0.85)
          }
        }
        Image(systemName: "arrow.right").font(.system(size: 13, weight: .bold))
      }
      .frame(maxWidth: .infinity)
    }
    .buttonStyle(BigButtonStyle())
    .keyboardShortcut(.defaultAction)
    .accessibilityLabel(PlanCopy.trialOffered ? "Start 7-day free trial of \(choice.shortName)" : "\(status.isExpired ? "Renew" : "Continue") with \(choice.shortName), \(PlanCopy.price(choice, yearly: yearly))")
    .accessibilityHint("Opens secure checkout in your browser")
  }

  @ViewBuilder private var licenceEntry: some View {
    if entering {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 8) {
          ThemeField(placeholder: "Paste your licence", text: $draft, onSubmit: activate)
          Button("Unlock", action: activate)
            .buttonStyle(PillButtonStyle(kind: .primary, filled: true))
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        if let error {
          Label(error, systemImage: "exclamationmark.triangle.fill")
            .textRole(.support, color: Theme.danger, weight: .medium)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .transition(.opacity)
    }
  }

  private var footer: some View {
    HStack {
      HStack(spacing: 4) {
        Text("Have a licence?").textRole(.support, color: Theme.ink2)
        Button { withAnimation(reduceMotion ? nil : Theme.feedback) { entering.toggle() } } label: {
          Text("Enter it").textRole(.support, color: Theme.blueText, weight: .semibold)
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel("Enter a licence")
      }
      Spacer()
      Button("Not now", action: dismiss)
        .buttonStyle(PillButtonStyle(kind: .neutral))
        .keyboardShortcut(.cancelAction)
        .accessibilityLabel("Not now, close")
    }
  }

  private func activate() {
    guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    if let e = center.activate(draft, config: config) { error = e.message } else { error = nil; draft = "" }
  }
}

/// "Yearly (Save 44%)" and "Monthly", in the app's segmented look.
private struct BillingToggle: View {
  @Binding var yearly: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    HStack(spacing: 4) {
      option(title: "Yearly", chip: PlanCopy.saveYearly, on: yearly) { yearly = true }
      option(title: "Monthly", chip: nil, on: !yearly) { yearly = false }
    }
    .padding(3)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.field))
    .frame(width: 270)
    .animation(reduceMotion ? nil : Theme.selection, value: yearly)
  }

  private func option(title: String, chip: String?, on: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 6) {
        Text(title).textRole(.support, color: on ? .white : Theme.ink2, weight: .semibold)
        if let chip {
          Text(chip)
            .font(Theme.font(10, .bold))
            .foregroundStyle(Color(hex: 0x053D22))
            .padding(.horizontal, 6)
            .frame(height: 16)
            .background(Capsule(style: .continuous).fill(Theme.green))
        }
      }
      .frame(maxWidth: .infinity, minHeight: 28)
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? Theme.blue : .clear))
      .contentShape(Rectangle())
    }
    .buttonStyle(PressScaleStyle())
    .accessibilityLabel(chip.map { "\(title), \($0)" } ?? title)
    .accessibilityAddTraits(on ? .isSelected : [])
  }
}

private struct UpgradePlanRow: View {
  let plan: Plan
  let yearly: Bool
  let selected: Bool
  /// More than one row: it is a choice (radio dot). One row: just a card.
  let offered: Bool
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      VStack(alignment: .leading, spacing: 10) {
        HStack(alignment: .center, spacing: 10) {
          Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 18))
            .foregroundStyle(selected ? Theme.blue : Theme.ink3.opacity(0.7))
          Text(plan.shortName).font(Theme.font(16, .semibold)).foregroundStyle(Theme.ink)
          if plan == .managed {
            Text("Recommended")
              .font(Theme.font(10.5, .semibold))
              .foregroundStyle(.white)
              .padding(.horizontal, 8)
              .frame(height: 20)
              .background(Capsule(style: .continuous).fill(Theme.blue))
          }
          Spacer(minLength: 8)
          VStack(alignment: .trailing, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
              Text(PlanCopy.headlinePrice(plan, yearly: yearly))
                .font(Theme.font(20, .bold)).foregroundStyle(Theme.ink)
                .contentTransition(.numericText())
              Text("/mo").textRole(.support, color: Theme.ink3, weight: .medium)
            }
            Text(PlanCopy.priceNote(plan, yearly: yearly)).font(Theme.font(11)).foregroundStyle(Theme.ink3)
              .contentTransition(.opacity)
          }
        }
        HStack(spacing: 14) {
          ForEach(Array(PlanCopy.benefits(plan).enumerated()), id: \.offset) { _, b in
            HStack(spacing: 6) {
              Image(systemName: b.0).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.blueText).frame(width: 15)
              Text(b.1).font(Theme.font(11.5)).foregroundStyle(Theme.ink2).lineLimit(1)
            }
            .fixedSize()
          }
          Spacer(minLength: 0)
        }
        .padding(.leading, 28)
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 13)
      .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(selected ? Theme.blueWash : (hovering ? Theme.cardHover : Theme.card)))
      .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
        .stroke(selected ? Theme.blue : Theme.border, lineWidth: selected ? 2 : 1))
      .shadow(color: Theme.shadow, radius: selected ? 6 : 3, x: 0, y: 1)
      .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
    .buttonStyle(PressScaleStyle())
    .onHover { hovering = $0 }
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(plan.shortName)" + (plan == .managed ? ", Recommended" : "") + ". \(PlanCopy.price(plan, yearly: yearly)). "
      + PlanCopy.benefits(plan).map(\.1).joined(separator: ", "))
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// The one big call to action: a blue gradient, 48 pt tall.
struct BigButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    Inner(configuration: configuration)
  }
  private struct Inner: View {
    let configuration: ButtonStyleConfiguration
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
      configuration.label
        .font(Theme.font(15, .semibold))
        .foregroundStyle(.white)
        .frame(minHeight: 48)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(PlanStyle.gradient))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(hovering ? 0.10 : 0)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
          .strokeBorder(LinearGradient(colors: [.white.opacity(0.4), .white.opacity(0)], startPoint: .top, endPoint: .center), lineWidth: 1))
        .shadow(color: Theme.blue.opacity(0.35), radius: hovering ? 12 : 8, x: 0, y: 4)
        .opacity(enabled ? 1 : 0.5)
        .scaleEffect(configuration.isPressed && !reduceMotion ? 0.985 : 1)
        .animation(reduceMotion ? nil : Theme.press, value: configuration.isPressed)
        .animation(reduceMotion ? nil : Theme.feedback, value: hovering)
        .onHover { hovering = $0 }
    }
  }
}

// MARK: - success sheet

/// "You're on Cloud": shown once, right after a licence is accepted. Confetti falls for about four seconds.
struct SuccessSheet: View {
  let tier: PlanTier
  let key: DictationKey
  var onAddKey: (() -> Void)?
  let dismiss: () -> Void
  /// Preview only: freezes the confetti this many seconds in.
  var confettiFrozenAt: Double?
  @State private var bounce = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ZStack(alignment: .top) {
      VStack(spacing: 0) {
        ZStack {
          HeroBackground(greenOffset: CGSize(width: 130, height: 50), whiteOffset: CGSize(width: -120, height: -70))
          badge
        }
        .frame(height: 150)
        .clipped()

        VStack(spacing: 10) {
          HStack(spacing: 8) {
            Text("You're on \(tier.name)").font(Theme.font(26, .bold)).foregroundStyle(Theme.ink)
            Image(systemName: "sparkles").font(.system(size: 22, weight: .semibold)).foregroundStyle(PlanStyle.gold)
          }
          nextStep
          Button(action: dismiss) { Text("Start talking").frame(maxWidth: .infinity) }
            .buttonStyle(BigButtonStyle())
            .keyboardShortcut(.defaultAction)
            .padding(.top, 10)
            .accessibilityLabel("Start talking")
          if tier == .byok, let onAddKey {
            Button("Add your key first", action: onAddKey)
              .buttonStyle(PillButtonStyle(kind: .primary))
              .accessibilityLabel("Add your key first, opens the Plan page")
          }
        }
        .padding(.horizontal, 36)
        .padding(.top, 22)
        .padding(.bottom, 24)
      }
      if !reduceMotion { Confetti(frozenAt: confettiFrozenAt).allowsHitTesting(false) } else { StaticSparkles().allowsHitTesting(false) }
    }
    .frame(width: 480)
    .background(Theme.page)
    .onAppear { bounce += 1 }
  }

  private var badge: some View {
    ZStack {
      Circle().fill(.white.opacity(0.2)).frame(width: 92, height: 92)
      Circle().stroke(.white.opacity(0.35), lineWidth: 1).frame(width: 92, height: 92)
      Image(systemName: tier == .cloud ? "sparkles" : "key.fill")
        .font(.system(size: 38, weight: .semibold))
        .foregroundStyle(.white)
        .symbolEffect(.bounce, options: .nonRepeating, value: reduceMotion ? 0 : bounce)
    }
    .accessibilityHidden(true)
  }

  @ViewBuilder private var nextStep: some View {
    if tier == .cloud {
      HStack(spacing: 8) {
        Text("Hold").textRole(.body, color: Theme.ink2)
        ThemeKeycaps(key: key)
        Text("and talk, anywhere.").textRole(.body, color: Theme.ink2)
      }
    } else {
      Text("Add your key or server on the Plan page.").textRole(.body, color: Theme.ink2)
    }
  }
}

/// Light confetti: 90 pieces in the app's colours fall from the top, then it stops and draws nothing.
private struct Confetti: View {
  var frozenAt: Double?
  @State private var start = Date()
  @State private var finished = false
  private static let duration = 4.2
  private static let colours: [Color] = [Color(hex: 0x3C84FF), Color(hex: 0x0F5BFF), Theme.green, .white, PlanStyle.gold, Color(hex: 0x93B4FF)]

  private static func unit(_ i: Int, _ salt: Int) -> Double {
    var x = UInt32(truncatingIfNeeded: (i &* 7919) &+ (salt &* 104_729) &+ 12_345)
    x = x &* 2_654_435_761
    x ^= x >> 15; x = x &* 2_246_822_519; x ^= x >> 13
    return Double(x % 10_000) / 10_000
  }

  var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: finished || frozenAt != nil)) { ctx in
      Canvas { c, size in
        let t = frozenAt ?? ctx.date.timeIntervalSince(start)
        guard t < Self.duration else { return }
        for i in 0..<90 {
          let delay = Self.unit(i, 2) * 0.9
          let age = t - delay
          guard age > 0 else { continue }
          let x0 = Self.unit(i, 1) * size.width
          let vy = 150 + Self.unit(i, 3) * 190
          let sway = 14 + Self.unit(i, 4) * 34
          let x = x0 + sin(age * (1.4 + Self.unit(i, 5) * 2) + Self.unit(i, 6) * 6) * sway
          let y = -16 + vy * age + 40 * age * age
          let fade = min(1, (Self.duration - t) / 0.9)
          let w = 5 + Self.unit(i, 7) * 5
          let colour = Self.colours[i % Self.colours.count]
          var p = Path()
          if i % 4 == 0 { p.addEllipse(in: CGRect(x: -w / 2, y: -w / 2, width: w, height: w)) }
          else { p.addRoundedRect(in: CGRect(x: -w / 2, y: -w * 0.3, width: w, height: w * 0.6), cornerSize: CGSize(width: 1, height: 1)) }
          let spin = Angle.radians(age * (2 + Self.unit(i, 8) * 5) + Self.unit(i, 9) * 6)
          let transform = CGAffineTransform(translationX: x, y: y).rotated(by: CGFloat(spin.radians))
          c.fill(p.applying(transform), with: .color(colour.opacity(fade)))
        }
      }
    }
    .onAppear {
      start = Date()
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.duration + 0.3) { finished = true }
    }
    .accessibilityHidden(true)
  }
}

/// The Reduce Motion stand-in: a few still sparkles.
private struct StaticSparkles: View {
  var body: some View {
    ZStack {
      ForEach(Array([(60.0, 30.0, 14.0), (410, 44, 18), (120, 110, 10), (360, 112, 12), (240, 18, 10)].enumerated()), id: \.offset) { _, s in
        Image(systemName: "sparkle").font(.system(size: s.2)).foregroundStyle(.white.opacity(0.8)).position(x: s.0, y: s.1)
      }
    }
    .accessibilityHidden(true)
  }
}

// MARK: - Home nudge

/// One quiet, dismissible card on Home for Free users. Dismissed, it stays away for 14 days. Never blocks anything.
struct UpgradeNudge: View {
  @ObservedObject var center: PlanCenter
  @ObservedObject var entitlements: Entitlements
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    if center.nudgeVisible() {
      HStack(spacing: 14) {
        Image(systemName: "laptopcomputer.and.iphone")
          .font(.system(size: 16, weight: .semibold))
          .foregroundStyle(.white)
          .frame(width: 38, height: 38)
          .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(PlanStyle.gradient))
          .accessibilityHidden(true)
        Text("Use JustSayIt on your iPhone too, with Cloud")
          .textRole(.body, weight: .semibold)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 8)
        Button("See plans") { center.showUpgrade(.managed) }
          .buttonStyle(PillButtonStyle(kind: .primary, filled: true))
          .accessibilityLabel("See plans")
        Button { withAnimation(reduceMotion ? nil : Theme.panel) { center.dismissNudge() } } label: {
          Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.ink3)
            .frame(width: 26, height: 26).contentShape(Circle())
        }
        .buttonStyle(PressScaleStyle())
        .accessibilityLabel("Dismiss")
        .help("Hide for 14 days")
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 12)
      .frame(maxWidth: .infinity)
      .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.blueWash))
      .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.blue.opacity(0.22), lineWidth: 1))
      .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
    }
  }
}
