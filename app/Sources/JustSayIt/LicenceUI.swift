import AppKit
import JSICore
import SwiftUI

// The paid unlock ("Your key") in the UI: the paywall sheet shown when a locked choice is picked on the Models page, and the
// Licence card in Settings. The licence itself is `Entitlements` (signed, offline-checked); Buy and Manage open the browser.
// `live` is false in the preview: nothing opens a browser and nothing real is saved (the preview's Entitlements sits on its
// own UserDefaults suite).

enum LicenceCopy {
  static let price = "US$1 a month, billed yearly (US$12)"
  static let paywallTitle = "Unlock your own key"
  static let what = "Use your own API key or your own server for speech recognition and tidy-up. Local mode stays free."
  static let cloudTitle = "JustSayIt Cloud: US$5 a month, billed yearly"
  static let cloudWhat = "Our server recognises your voice and tidies the text, so you need no API key and nothing to set up. Billed US$60 a year, or US$8.99 monthly. Cancel any time."
}

private func dateText(_ d: Date) -> String { d.formatted(date: .abbreviated, time: .omitted) }

/// Where the unlocked message of a `justsayit://license?key=…` link is shown, and the same steps for a pasted licence.
@MainActor
enum LicenceActivation {
  /// Saves the licence from a link and tells the user the result in a small alert.
  static func handle(link key: String, entitlements: Entitlements = .shared) {
    let alert = NSAlert()
    switch entitlements.setLicence(key) {
    case .success(let p):
      alert.messageText = "Unlocked"
      if p.has("cloud") {
        let switched = ModelConfig.shared.adoptCloud(after: p)
        alert.informativeText = "JustSayIt Cloud is on" + (p.paidUntil.map { ", paid until \(dateText($0))." } ?? ".")
          + (switched ? " It is now your recognition mode (change it any time on the Models page)." : "")
      } else {
        alert.informativeText = "Cloud API and Your server are unlocked" + (p.paidUntil.map { ", paid until \(dateText($0))." } ?? ".")
      }
    case .failure(let e):
      alert.alertStyle = .warning
      alert.messageText = "Couldn't unlock"
      alert.informativeText = e.message
    }
    alert.addButton(withTitle: "OK")
    NSApp.activate(ignoringOtherApps: true)
    alert.runModal()
  }
}

// MARK: - paywall sheet

struct PaywallSheet: View {
  @ObservedObject var entitlements: Entitlements
  let live: Bool
  var startEntering = false
  let dismiss: () -> Void
  @State private var entering = false
  @State private var draft = ""
  @State private var error: String?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var unlocked: Bool { entitlements.licenceGrantsBYOK }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      if unlocked {
        SectionHeader(symbol: "checkmark.seal.fill", title: "Unlocked",
                      detail: (entitlements.hasCloud ? "JustSayIt Cloud, Cloud API and Your server are ready" : "Cloud API and Your server are ready")
                        + (entitlements.licence?.paidUntil.map { ", paid until \(dateText($0))." } ?? "."),
                      tint: .blue, titleRole: .section)
        HStack { Spacer(); Button("Done", action: dismiss).buttonStyle(PillButtonStyle(kind: .primary, filled: true)).keyboardShortcut(.defaultAction) }
      } else {
        SectionHeader(symbol: "key.fill", title: LicenceCopy.paywallTitle, detail: "\(LicenceCopy.price). \(LicenceCopy.what)",
                      titleRole: .section)
        HStack(spacing: 10) {
          Button { if live { NSWorkspace.shared.open(LicenseService.buyURL) } } label: { Label("Buy", systemImage: "cart") }
            .buttonStyle(PillButtonStyle(kind: .primary, filled: true))
          Button("Enter licence") { withAnimation(reduceMotion ? nil : Theme.feedback) { entering.toggle() } }
            .buttonStyle(PillButtonStyle(kind: .neutral))
          Spacer(minLength: 8)
          Button("Not now", action: dismiss).buttonStyle(PillButtonStyle(kind: .neutral))
            .keyboardShortcut(.cancelAction)
        }
        if entering {
          VStack(alignment: .leading, spacing: 8) {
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
            Text("After buying, the page shows your licence with an Open in JustSayIt button.")
              .textRole(.support, color: Theme.ink3)
          }
          .transition(.opacity)
        }
      }
    }
    .padding(22)
    .frame(width: 460)
    .background(Theme.page)
    .onAppear { if startEntering { entering = true } }
  }

  private func activate() {
    switch entitlements.setLicence(draft) {
    case .success(let p):
      error = nil; draft = ""
      if live, p.has("cloud") { ModelConfig.shared.adoptCloud(after: p) }
    case .failure(let e): error = e.message
    }
  }
}

// MARK: - Settings > Licence

struct LicenceSettingsView: View {
  @EnvironmentObject var model: MainModel
  var body: some View { LicenceCard(entitlements: model.config.entitlements, live: model.live) }
}

private struct LicenceCard: View {
  @ObservedObject var entitlements: Entitlements
  let live: Bool
  @State private var sheet = false
  @State private var enterFirst = false
  @State private var confirmingRemove = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var state: Entitlements.LicenceState { entitlements.licenceState }

  private var detail: String {
    switch state {
    case .active(let p):
      let until = p.paidUntil.map { "Paid until \(dateText($0)); renews until you cancel." } ?? "Active."
      return until + (p.email.map { " \($0)" } ?? "")
    case .expired(let p):
      return "Expired" + (p.paidUntil.map { " on \(dateText($0))" } ?? "") + (p.has("cloud") ? ". Renew to use JustSayIt Cloud again." : ". Renew to use Cloud API and Your server again.")
    case .none:
      return entitlements.betaUnlock
        ? "This is a beta build: everything is unlocked. A licence is used once the beta ends."
        : "Local mode is free. JustSayIt Cloud is US$5 a month, billed yearly; your own key (Cloud API, Your server) is \(LicenceCopy.price)."
    }
  }

  private var title: String {
    switch state {
    case .active(let p): p.has("cloud") ? "Licence: JustSayIt Cloud" : "Licence: your key is unlocked"
    case .expired: "Licence expired"
    case .none: entitlements.betaUnlock ? "Licence: beta, all unlocked" : "Licence"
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
    .sheet(isPresented: $sheet) {
      PaywallSheet(entitlements: entitlements, live: live, startEntering: enterFirst) { sheet = false }
    }
  }

  @ViewBuilder private var buttons: some View {
    HStack(spacing: 8) {
      switch state {
      case .none:
        if !entitlements.betaUnlock {
          Button("Buy") { if live { NSWorkspace.shared.open(LicenseService.buyURL) } }
            .buttonStyle(PillButtonStyle(kind: .primary, filled: true))
        }
        Button("Enter licence") { enterFirst = true; sheet = true }.buttonStyle(PillButtonStyle(kind: .primary))
      case .active, .expired:
        if case .expired = state {
          Button("Renew") { if live { NSWorkspace.shared.open(entitlements.licence?.has("cloud") == true ? LicenseService.buyCloudURL(yearly: true) : LicenseService.buyURL) } }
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

// MARK: - JustSayIt Cloud card (Models page)

extension ModelConfig {
  /// After a licence with "cloud" is added: a Mac still on "On this Mac" moves to JustSayIt Cloud (the user just paid for it).
  /// Anyone who picked Cloud API or Your server on purpose stays there. Returns true when the mode changed.
  @discardableResult
  func adoptCloud(after payload: LicensePayload) -> Bool {
    guard payload.has("cloud"), mode == .local else { return false }
    mode = .justsayitCloud
    return true
  }
}

/// The settings card under the mode cards when JustSayIt Cloud is picked: the paywall without a Cloud licence
/// (Buy yearly / Buy monthly / Enter licence), the status with one.
struct CloudSettingsCard: View {
  @ObservedObject var entitlements: Entitlements
  let live: Bool
  @State private var sheet = false
  @State private var enterFirst = false

  var body: some View {
    SettingsCard {
      if entitlements.hasCloud {
        SectionHeader(symbol: "checkmark.seal.fill", title: "JustSayIt Cloud is on",
                      detail: (entitlements.licence?.paidUntil.map { "Paid until \(dateText($0)). " } ?? "")
                        + "Your voice goes to our server to be recognised and tidied up, and is not kept. If anything goes wrong (offline, over the daily allowance), dictation runs on this Mac.",
                      tint: .blue)
        if let text = entitlements.licenceText, let url = LicenseService.portalURL(licence: text), entitlements.licence?.customer != nil {
          HStack(spacing: 8) {
            Button("Manage subscription") { if live { NSWorkspace.shared.open(url) } }.buttonStyle(PillButtonStyle(kind: .neutral))
            Spacer(minLength: 0)
          }
        }
      } else {
        SectionHeader(symbol: "sparkles", title: LicenceCopy.cloudTitle, detail: LicenceCopy.cloudWhat)
        Label(expiredNote ?? "Until you subscribe, dictation runs on this Mac.", systemImage: "info.circle")
          .textRole(.support, color: expiredNote == nil ? Theme.ink2 : Theme.danger, weight: .medium)
          .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 10) {
          Button { if live { NSWorkspace.shared.open(LicenseService.buyCloudURL(yearly: true)) } } label: { Label("Buy yearly (US$60)", systemImage: "cart") }
            .buttonStyle(PillButtonStyle(kind: .primary, filled: true))
          Button("Buy monthly (US$8.99)") { if live { NSWorkspace.shared.open(LicenseService.buyCloudURL(yearly: false)) } }
            .buttonStyle(PillButtonStyle(kind: .neutral))
          Spacer(minLength: 8)
          Button("Enter licence") { enterFirst = true; sheet = true }.buttonStyle(PillButtonStyle(kind: .neutral))
        }
      }
    }
    .sheet(isPresented: $sheet) {
      PaywallSheet(entitlements: entitlements, live: live, startEntering: enterFirst) { sheet = false }
    }
  }

  /// A licence with Cloud that ran out.
  private var expiredNote: String? {
    if case .expired(let p) = entitlements.licenceState, p.has("cloud") { return "Your licence has expired. Renew it, or dictation runs on this Mac." }
    return nil
  }
}
