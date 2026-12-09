import JSICore
import SwiftUI

// The licence screen: JustSayIt Cloud (US$5 a month, billed yearly) is unlocked by a signed licence, the same one the Mac
// uses. Get it by buying on the web (the page shows an "Open in JustSayIt" button that opens justsayit://license?key=...)
// or paste it here. The licence is proof of a purchase, not a secret; it is checked on the phone (JSICore License) and by
// the Worker on every Cloud request.

struct LicenceView: View {
  @EnvironmentObject var model: AppModel
  @EnvironmentObject var settings: Settings
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL
  @State private var draft = ""
  @State private var error: String?
  @State private var confirmRemove = false

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          if let m = model.licenceMessage {
            Label(m, systemImage: settings.hasCloud || settings.licence != nil ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
              .font(Theme.font(14, .semibold))
              .foregroundStyle(settings.licence != nil ? Theme.greenText : Theme.danger)
              .fixedSize(horizontal: false, vertical: true)
              .frame(maxWidth: .infinity, alignment: .leading)
              .card()
          }
          status
          if !settings.hasCloud { buy }
          enter
          if settings.licenceText != nil { manage }
        }
        .padding(.horizontal, 20).padding(.vertical, 8).padding(.bottom, 24)
      }
      .scrollDismissesKeyboard(.interactively)
      .background(Theme.page.ignoresSafeArea())
      .navigationTitle("Licence")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
    }
    .tint(Theme.blue)
    .onDisappear { model.licenceMessage = nil }
  }

  // MARK: parts

  private var status: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 10) {
        Image(systemName: settings.hasCloud ? "sparkles" : "key").font(.system(size: 20)).foregroundStyle(Theme.blueText).frame(width: 28)
        Text(statusTitle).font(Theme.font(17, .semibold)).foregroundStyle(Theme.ink)
      }
      Text(statusDetail).font(Theme.font(14)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .card()
  }

  private var statusTitle: String {
    if settings.hasCloud { return "JustSayIt Cloud is on" }
    if settings.licenceExpired { return "Licence expired" }
    if settings.licence != nil { return "Licence saved" }
    return "JustSayIt Cloud"
  }

  private var statusDetail: String {
    if let p = settings.licence {
      let until = p.paidUntil.map { $0.formatted(date: .abbreviated, time: .omitted) }
      if p.isExpired() { return "It ended" + (until.map { " on \($0)" } ?? "") + ". Renew it, or add the new licence below." }
      if p.has("cloud") {
        return "Our server recognises your voice and tidies the text, on every device you add this licence to." + (until.map { " Paid until \($0); it renews until you cancel." } ?? "")
      }
      return "This licence is for your own key and server. It does not include JustSayIt Cloud."
    }
    return "Nothing to set up: our server recognises your voice and tidies the text. US$5 a month, billed yearly (US$60), or US$8.99 monthly. Audio is processed, not stored."
  }

  private var buy: some View {
    VStack(alignment: .leading, spacing: 10) {
      Button { openURL(LicenseService.buyCloudURL(yearly: true)) } label: { Label("Buy yearly (US$60)", systemImage: "cart").frame(maxWidth: .infinity) }
        .buttonStyle(PillButtonStyle(filled: true))
      Button { openURL(LicenseService.buyCloudURL(yearly: false)) } label: { Text("Buy monthly (US$8.99)").frame(maxWidth: .infinity) }
        .buttonStyle(PillButtonStyle())
      Text("After buying, the page shows your licence with an Open in JustSayIt button.")
        .font(Theme.font(12)).foregroundStyle(Theme.ink3)
    }
    .card()
  }

  private var enter: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("ENTER A LICENCE").font(Theme.font(12, .semibold)).foregroundStyle(Theme.ink3)
      TextField("Paste your licence", text: $draft, axis: .vertical)
        .lineLimit(2...5)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .font(Theme.font(14))
        .padding(.horizontal, 12).padding(.vertical, 10).frame(minHeight: 44)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.field))
      if let error {
        Label(error, systemImage: "exclamationmark.triangle.fill").font(Theme.font(13, .medium)).foregroundStyle(Theme.danger)
          .fixedSize(horizontal: false, vertical: true)
      }
      HStack(spacing: 10) {
        Button("Paste") { if let s = UIPasteboard.general.string { draft = s; error = nil } }.buttonStyle(PillButtonStyle())
        Button("Unlock") { unlock() }
          .buttonStyle(PillButtonStyle(filled: true))
          .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .card()
  }

  private var manage: some View {
    VStack(alignment: .leading, spacing: 10) {
      if let text = settings.licenceText, settings.licence?.customer != nil, let url = LicenseService.portalURL(licence: text) {
        Button { openURL(url) } label: { Text("Manage subscription").frame(maxWidth: .infinity) }.buttonStyle(PillButtonStyle())
      }
      if confirmRemove {
        HStack(spacing: 10) {
          Button("Keep it") { confirmRemove = false }.buttonStyle(PillButtonStyle())
          Button("Remove licence") { settings.removeLicence(); confirmRemove = false }.buttonStyle(PillButtonStyle(filled: true, danger: true))
        }
      } else {
        Button("Remove licence from this iPhone") { confirmRemove = true }.buttonStyle(PillButtonStyle(danger: true))
      }
    }
    .card()
  }

  private func unlock() {
    switch settings.setLicence(draft) {
    case .success(let p):
      error = nil; draft = ""
      model.licenceMessage = p.has("cloud") ? "JustSayIt Cloud is on." : "Licence saved. It does not include JustSayIt Cloud."
    case .failure(let e):
      error = e.message
    }
  }
}

/// Tidy-up style when JustSayIt Cloud does the tidy-up: Off (raw), Spoken or Written. No provider, key or model to pick.
struct TidyStylePicker: View {
  @EnvironmentObject var settings: Settings

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Picker("Style", selection: Binding(get: { settings.tidyStyle }, set: { settings.tidyStyle = $0 })) {
        ForEach(TidyStyle.allCases) { Text($0.title).tag($0) }
      }
      .pickerStyle(.segmented)
      Text(settings.tidyStyle.detail).font(Theme.font(13)).foregroundStyle(Theme.ink2)
    }
  }
}
