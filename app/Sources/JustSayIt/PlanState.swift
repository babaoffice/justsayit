import AppKit
import JSICore
import SwiftUI

// Which plan this copy is on, and the one place that decides when the upgrade sheet, the success sheet and the Home nudge
// show. Everything that shows a plan (the sidebar chip, the Plan page, the menu bar, Home) reads `PlanStatus`; everything
// that opens a sheet goes through `PlanCenter`, so there is one upgrade sheet no matter where it was asked for.
// Free users are never limited and never interrupted: nothing here shows while dictating.

/// The plan a person pays for. (`Plan` in ModelConfig.swift is the engine choice: where speech is turned into text.)
enum PlanTier: Equatable {
  case free, byok, cloud

  var name: String {
    switch self {
    case .free: "Free"
    case .byok: "Your key"
    case .cloud: "Cloud"
    }
  }
}

extension Plan {
  var tier: PlanTier {
    switch self {
    case .local: .free
    case .byok: .byok
    case .managed: .cloud
    }
  }
  /// The short names used on the Plan page, the chip and the sheets.
  var shortName: String { tier.name }
  var symbol: String {
    switch self {
    case .local: "laptopcomputer"
    case .byok: "key.fill"
    case .managed: "sparkles"
    }
  }
}

/// What the entitlements say, in the words the UI uses.
struct PlanStatus: Equatable {
  var tier: PlanTier
  /// A licence that ran out: the plan it was for. The tier is `.free` meanwhile.
  var expiredFrom: PlanTier?
  /// A beta build: Your key is unlocked for everyone, no licence needed.
  var beta: Bool
  var paidUntil: Date?

  init(_ e: Entitlements) {
    beta = false
    if e.hasCloud {
      tier = .cloud
      paidUntil = e.licence?.paidUntil
    } else if e.licenceGrantsBYOK {
      tier = .byok
      paidUntil = e.licence?.paidUntil
    } else if e.betaUnlock {
      tier = .byok
      beta = true
    } else if case .expired(let p) = e.licenceState {
      tier = .free
      expiredFrom = p.has("cloud") ? .cloud : .byok
    } else {
      tier = .free
    }
  }

  /// Plainly Free: no licence, nothing expired, not a beta build. Only these people see the nudge.
  var isFree: Bool { tier == .free && expiredFrom == nil }
  var isExpired: Bool { expiredFrom != nil }
  /// Free or Your key can still move up to Cloud; Cloud cannot.
  var canUpgrade: Bool { !beta && tier != .cloud }

  /// The chip text.
  var label: String { isExpired ? "Expired" : (beta ? "Beta" : tier.name) }
  var callToAction: String? { isExpired ? "Renew" : (isFree ? "Upgrade" : nil) }

  /// The menu bar line: "Plan: Free · Upgrade…".
  var menuLine: String {
    let base = "Plan: " + label
    switch (isExpired, isFree, tier) {
    case (true, _, _): return base + " · Renew…"
    case (_, true, _): return base + " · Upgrade…"
    case (_, _, .byok) where !beta: return base + " · Upgrade…"
    default: return base
    }
  }

  /// The line under the Plan page title.
  var subtitle: String {
    func until() -> String { paidUntil.map { " · paid until " + $0.formatted(date: .abbreviated, time: .omitted) } ?? "" }
    if beta { return "Beta build: Your key is unlocked." }
    if let from = expiredFrom { return "Your \(from.name) plan has ended. You're on Free." }
    switch tier {
    case .free: return "You're on Free."
    case .byok: return "You're on Your key" + until()
    case .cloud: return "You're on Cloud" + until()
    }
  }
}

extension Entitlements {
  var planStatus: PlanStatus { PlanStatus(self) }

  /// Whether this copy may use the engine choice `p`.
  func owns(_ p: Plan) -> Bool {
    switch p {
    case .local: true
    case .byok: hasBYOK
    case .managed: hasCloud
    }
  }
}

extension ModelConfig {
  /// The plan really in use: the saved choice when it is allowed, else Free (dictation then runs on this Mac).
  var effectivePlan: Plan { entitlements.owns(plan) ? plan : .local }

  /// After a licence with "cloud" is added: a Mac still on Free moves to Cloud (the user just paid for it).
  /// Anyone who picked Cloud API or Your server on purpose stays there. Returns true when the mode changed.
  @discardableResult
  func adoptCloud(after payload: LicensePayload) -> Bool {
    guard payload.has("cloud"), mode == .local else { return false }
    mode = .justsayitCloud
    return true
  }
}

// MARK: - copy and prices (one place, so every screen says the same)

enum PlanCopy {
  static let saveYearly = "Save 44%"
  static let trust = "Secure checkout by Stripe · Cancel anytime in two clicks"
  static let nudgeDays = 14

  /// "7-day free trial": off until the Worker and Stripe offer one. Built into the app as `JSITrial` in Info.plist
  /// (tools/build-app.sh: JSI_TRIAL=1). A bare `swift run` build has no Info.plist, so it is off there too.
  /// `--preview-trial` turns it on in the preview window only, to look at the sheet.
  static var trialOffered: Bool {
    if CommandLine.arguments.contains("--preview-window"), CommandLine.arguments.contains("--preview-trial") { return true }
    return (Bundle.main.object(forInfoDictionaryKey: "JSITrial") as? Bool) ?? false
  }

  /// "US$60 / year", "US$8.99 / month" or "US$12 / year".
  static func price(_ p: Plan, yearly: Bool) -> String {
    switch p {
    case .local: "Free"
    case .byok: "US$12 / year"
    case .managed: yearly ? "US$60 / year" : "US$8.99 / month"
    }
  }
  /// The big number of a plan row: "US$5", "US$8.99", "US$1".
  static func headlinePrice(_ p: Plan, yearly: Bool) -> String {
    switch p {
    case .local: "Free"
    case .byok: "US$1"
    case .managed: yearly ? "US$5" : "US$8.99"
    }
  }
  /// The small text under it.
  static func priceNote(_ p: Plan, yearly: Bool) -> String {
    switch p {
    case .local: "Always free"
    case .byok: "billed yearly (US$12)"
    case .managed: yearly ? "billed yearly (US$60)" : "billed monthly"
    }
  }
  static func buyURL(_ p: Plan, yearly: Bool) -> URL {
    p == .managed ? LicenseService.buyCloudURL(yearly: yearly) : LicenseService.buyURL
  }

  /// Three short benefits (five words at most each): (symbol, text).
  static func benefits(_ p: Plan) -> [(String, String)] {
    switch p {
    case .local: [("wifi.slash", "Works offline"), ("lock.fill", "Stays on this Mac"), ("memorychip", "Needs about 2 GB")]
    case .byok: [("key.fill", "Use your own key"), ("server.rack", "Or your own server"), ("wand.and.stars", "Choose your tidy-up")]
    case .managed: [("laptopcomputer.and.iphone", "On every device"), ("bolt.fill", "Nothing to set up"), ("key.fill", "Includes Your key")]
    }
  }
  /// One short line per plan (six words at most).
  static func line(_ p: Plan) -> String {
    switch p {
    case .local: "Runs on this Mac"
    case .byok: "Bring your own provider"
    case .managed: "Nothing to set up"
    }
  }
}

// MARK: - what is showing

enum PlanSheet: Identifiable, Equatable {
  case upgrade(preselect: Plan?, enterLicence: Bool)
  case success(PlanTier)

  var id: String {
    switch self {
    case .upgrade: "upgrade"
    case .success(let t): "success-\(t.name)"
    }
  }
}

/// Which sheet is up and whether the Home nudge shows. One per window; the preview gets its own on in-memory state.
@MainActor
final class PlanCenter: ObservableObject {
  static let nudgeKey = "upgradeNudgeDismissedAt"

  let live: Bool
  let entitlements: Entitlements
  private let defaults: UserDefaults
  @Published var sheet: PlanSheet?
  @Published private(set) var nudgeDismissedAt: Date?

  /// `live` false (the preview): the dismissal is kept in memory only, never in the real defaults.
  init(live: Bool, entitlements: Entitlements, defaults: UserDefaults = .standard) {
    self.live = live
    self.entitlements = entitlements
    self.defaults = defaults
    nudgeDismissedAt = live ? defaults.object(forKey: Self.nudgeKey) as? Date : nil
  }

  var status: PlanStatus { entitlements.planStatus }

  func showUpgrade(_ preselect: Plan? = nil, enterLicence: Bool = false) {
    sheet = .upgrade(preselect: preselect, enterLicence: enterLicence)
  }

  func celebrate(_ tier: PlanTier) { sheet = .success(tier) }

  /// Saves a licence (pasted, or from a `justsayit://license` link) and, when it is good, shows the success sheet.
  /// Returns the reason when it is not.
  @discardableResult
  func activate(_ text: String, config: ModelConfig) -> LicenseError? {
    switch entitlements.setLicence(text) {
    case .failure(let e): return e
    case .success(let p):
      config.adoptCloud(after: p)
      celebrate(p.has("cloud") ? .cloud : .byok)
      return nil
    }
  }

  // MARK: Home nudge

  /// Hidden for `days` after a dismissal. Pure, so the self-check can run it.
  nonisolated static func nudgeHidden(dismissedAt: Date?, now: Date, days: Int = PlanCopy.nudgeDays) -> Bool {
    guard let d = dismissedAt else { return false }
    return now.timeIntervalSince(d) < Double(days) * 86_400
  }

  func nudgeVisible(now: Date = Date()) -> Bool {
    status.isFree && !Self.nudgeHidden(dismissedAt: nudgeDismissedAt, now: now)
  }

  func dismissNudge(now: Date = Date()) {
    nudgeDismissedAt = now
    if live { defaults.set(now, forKey: Self.nudgeKey) }
  }
}

/// Puts the upgrade and success sheets on the window.
struct PlanSheets: ViewModifier {
  @ObservedObject var center: PlanCenter
  let config: ModelConfig
  let keys: HotkeySettings
  let openPlanPage: () -> Void

  func body(content: Content) -> some View {
    content.sheet(item: $center.sheet) { s in
      switch s {
      case .upgrade(let pre, let enter):
        UpgradeSheet(entitlements: center.entitlements, center: center, config: config, preselect: pre,
                     startEntering: enter) { center.sheet = nil }
      case .success(let tier):
        SuccessSheet(tier: tier, key: keys.key,
                     onAddKey: { config.plan = .byok; center.sheet = nil; openPlanPage() },
                     dismiss: { center.sheet = nil })
      }
    }
  }
}
