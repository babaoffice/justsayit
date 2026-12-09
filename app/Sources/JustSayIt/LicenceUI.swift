import AppKit
import JSICore
import SwiftUI

// Licences in the UI: a `justsayit://license` link or a pasted licence ends in the success sheet (PlanState.swift /
// UpgradeSheet.swift), and the Licence card in Settings. The licence itself is `Entitlements` (signed, offline-checked).
// Buy lives in the upgrade sheet only. `live` is false in the preview: nothing opens a browser and nothing real is saved.

private func dateText(_ d: Date) -> String { d.formatted(date: .abbreviated, time: .omitted) }

/// Where a `justsayit://license?key=…` link is handled: the window opens and shows "You're on …". A licence that does not
/// verify still gets a small alert (nobody is looking at a sheet for it).
@MainActor
enum LicenceActivation {
  static func handle(link key: String) {
    MainWindowController.shared.present { model in
      guard let e = model.plan.activate(key, config: model.config) else { return }
      let alert = NSAlert()
      alert.alertStyle = .warning
      alert.messageText = "Couldn't unlock"
      alert.informativeText = e.message
      alert.addButton(withTitle: "OK")
      alert.runModal()
    }
  }
}

// MARK: - Settings > Licence

struct LicenceSettingsView: View {
  @EnvironmentObject var model: MainModel
  var body: some View { LicenceCard(entitlements: model.config.entitlements, center: model.plan, live: model.live) }
}

private struct LicenceCard: View {
  @ObservedObject var entitlements: Entitlements
  let center: PlanCenter
  let live: Bool
  @State private var confirmingRemove = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var state: Entitlements.LicenceState { entitlements.licenceState }

  private var detail: String {
    switch state {
    case .active(let p):
      let until = p.paidUntil.map { "Paid until \(dateText($0)); renews until you cancel." } ?? "Active."
      return until + (p.email.map { " \($0)" } ?? "")
    case .expired(let p):
      return "Ended" + (p.paidUntil.map { " on \(dateText($0))" } ?? "") + ". Renew to use \(p.has("cloud") ? "Cloud" : "Your key") again."
    case .none:
      return entitlements.betaUnlock ? "Beta build: Your key is unlocked." : "You're on Free. Upgrade for Cloud or Your key."
    }
  }

  private var title: String {
    switch state {
    case .active(let p): p.has("cloud") ? "Licence: Cloud" : "Licence: Your key"
    case .expired: "Licence ended"
    case .none: "Licence"
    }
  }

  var body: some View {
    SettingsCard {
      HStack(alignment: .center, spacing: 16) {
        SectionHeader(symbol: "key", title: title, detail: detail,
                      tint: { if case .expired = state { return .danger } else { return .blue } }(),
                      detailColor: { if case .expired = state { return Theme.danger } else { return Theme.ink2 } }())
        Spacer(minLength: 8)
        buttons
      }
    }
  }

  @ViewBuilder private var buttons: some View {
    HStack(spacing: 8) {
      switch state {
      case .none:
        if !entitlements.betaUnlock {
          Button("Upgrade") { center.showUpgrade() }.buttonStyle(PillButtonStyle(kind: .primary, filled: true))
        }
        Button("Enter licence") { center.showUpgrade(enterLicence: true) }.buttonStyle(PillButtonStyle(kind: .primary))
      case .active, .expired:
        if case .expired = state {
          Button("Renew") { center.showUpgrade(entitlements.licence?.has("cloud") == true ? .managed : .byok) }
            .buttonStyle(PillButtonStyle(kind: .primary, filled: true))
        }
        if let text = entitlements.licenceText, let url = LicenseService.portalURL(licence: text), entitlements.licence?.customer != nil {
          Button("Manage") { if live { NSWorkspace.shared.open(url) } }.buttonStyle(PillButtonStyle(kind: .neutral))
          if entitlements.licence?.subscription != nil, let cancelURL = LicenseService.portalURL(licence: text, cancel: true) {
            Button("Cancel subscription") { if live { NSWorkspace.shared.open(cancelURL) } }.buttonStyle(PillButtonStyle(kind: .neutral))
          }
        }
        if confirmingRemove {
          Button("Cancel") { confirmingRemove = false }.buttonStyle(PillButtonStyle(kind: .neutral))
          Button("Remove") { entitlements.removeLicence(); confirmingRemove = false }.buttonStyle(PillButtonStyle(kind: .danger, filled: true))
        } else {
          Button("Remove") { withAnimation(reduceMotion ? nil : Theme.feedback) { confirmingRemove = true } }
            .buttonStyle(PillButtonStyle(kind: .danger))
        }
      }
    }
  }
}
