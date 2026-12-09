import JSICore
import SwiftUI

struct SettingsView: View {
  @EnvironmentObject var model: AppModel
  @EnvironmentObject var settings: Settings
  @Environment(\.dismiss) private var dismiss
  @State private var primary = LanguagePreference.primary() ?? "yue"
  @State private var secondary: String? = LanguagePreference.stored().dropFirst().first
  @State private var showDownload = false
  @State private var confirmClear = false
  @State private var tryText = ""
  @FocusState private var tryFocused: Bool

  private let spoken: [(code: String, title: String)] = [("yue", "Cantonese 廣東話"), ("zh", "Mandarin 普通話"), ("en", "English")]

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 22) {
          recognition
          licenceSection
          tidy
          languages
          keyboard
          results
          about
        }
        .padding(.horizontal, 20).padding(.vertical, 8).padding(.bottom, 24)
      }
      .scrollDismissesKeyboard(.interactively)
      .background(Theme.page.ignoresSafeArea())
      .navigationTitle("Settings")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
      .sheet(isPresented: $showDownload) { ModelDownloadView().environmentObject(model) }
    }
    .tint(Theme.blue)
  }

  // MARK: sections

  private func section<Content: View>(_ title: String, footer: String? = nil, @ViewBuilder _ content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title.uppercased()).font(Theme.font(12, .semibold)).foregroundStyle(Theme.ink3).padding(.leading, 4)
      VStack(alignment: .leading, spacing: 14) { content() }.card()
      if let footer { Text(footer).font(Theme.font(12)).foregroundStyle(Theme.ink3).padding(.horizontal, 4) }
    }
  }

  private var recognition: some View {
    section("Speech to text", footer: "JustSayIt Cloud: audio is processed on our server, not stored. Your key: audio goes straight to the provider, never through JustSayIt. On this iPhone: nothing leaves the phone.") {
      Picker("Where", selection: Binding(get: { settings.mode }, set: { settings.mode = $0 })) {
        ForEach(RecognitionMode.allCases) { Text($0.title).tag($0) }
      }
      .pickerStyle(.segmented)
      if settings.mode == .cloudAPI {
        SpeechProviderForm()
        Divider()
      } else {
        Text(settings.mode.detail).font(Theme.font(14)).foregroundStyle(Theme.ink2)
        if settings.mode == .justsayitCloud && !settings.hasCloud {
          Button("Add your licence") { model.showLicence = true }.buttonStyle(PillButtonStyle(filled: true))
        }
      }
      modelRow
      if settings.mode != .onDevice {
        Toggle(isOn: Binding(get: { settings.fallbackOnDevice }, set: { settings.fallbackOnDevice = $0 })) {
          Text("Use on-device if the cloud fails").font(Theme.font(15)).foregroundStyle(Theme.ink)
        }
        .disabled(!model.speechInstalled)
      }
    }
  }

  private var modelRow: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text("On-device model (SenseVoice)").font(Theme.font(15, .semibold)).foregroundStyle(Theme.ink)
          Text(model.speechInstalled ? "Installed · \(ByteCountFormatter.string(fromByteCount: model.modelBytesOnDisk, countStyle: .file))"
                                     : "Optional · \(ByteCountFormatter.string(fromByteCount: ModelFiles.speechDownloadBytes, countStyle: .file)) download")
            .font(Theme.font(13)).foregroundStyle(Theme.ink2)
        }
        Spacer()
        if model.speechInstalled {
          Button("Delete", role: .destructive) { model.deleteSpeechModel() }.buttonStyle(PillButtonStyle(danger: true))
        } else {
          Button("Download") { showDownload = true }.buttonStyle(PillButtonStyle(filled: true))
        }
      }
    }
  }

  private var tidy: some View {
    if settings.mode == .justsayitCloud {
      return AnyView(section("Tidy-up", footer: "Included in JustSayIt Cloud: our server fixes words and punctuation in the same request.") {
        TidyStylePicker()
      })
    }
    return AnyView(section("Tidy-up (cloud)", footer: "After speech to text, your own chat model fixes words and punctuation. The text is sent to the provider you pick.") {
      TidyForm()
    })
  }

  private var licenceSection: some View {
    section("Licence") {
      VStack(alignment: .leading, spacing: 10) {
        Text(licenceLine).font(Theme.font(14)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
        Button(settings.licenceText == nil ? "Add licence" : "Licence details") { model.showLicence = true }
          .buttonStyle(PillButtonStyle(filled: settings.licenceText == nil))
      }
    }
  }

  private var licenceLine: String {
    if let p = settings.licence {
      let until = p.paidUntil.map { $0.formatted(date: .abbreviated, time: .omitted) }
      if p.isExpired() { return "Your licence has expired" + (until.map { " on \($0)" } ?? "") + "." }
      return (p.has("cloud") ? "JustSayIt Cloud is on" : "Licence saved (your own key)") + (until.map { ", paid until \($0)." } ?? ".")
    }
    return "No licence yet. JustSayIt Cloud is US$5 a month, billed yearly (or US$8.99 monthly)."
  }

  private var languages: some View {
    section("Languages you speak") {
      HStack {
        Text("Main").font(Theme.font(15)).foregroundStyle(Theme.ink)
        Spacer()
        Picker("Main", selection: $primary) { ForEach(spoken, id: \.code) { Text($0.title).tag($0.code) } }
          .labelsHidden()
          .onChange(of: primary) { _, p in if secondary == p { secondary = nil }; save() }
      }
      HStack {
        Text("Second").font(Theme.font(15)).foregroundStyle(Theme.ink)
        Spacer()
        Picker("Second", selection: $secondary) {
          Text("None").tag(String?.none)
          ForEach(spoken.filter { $0.code != primary }, id: \.code) { Text($0.title).tag(String?.some($0.code)) }
        }
        .labelsHidden()
        .onChange(of: secondary) { _, _ in save() }
      }
    }
  }

  private func save() { LanguagePreference.save([primary] + (secondary.map { [$0] } ?? [])) }

  private var keyboard: some View {
    section("Keyboard",
            footer: "The keyboard only talks to this app on the phone. Full Access is needed to receive your dictation; the keyboard never uses the network and never reads what you type.") {
      VStack(alignment: .leading, spacing: 10) {
        step(1, "Open iPhone Settings > General > Keyboard > Keyboards > Add New Keyboard, and pick JustSayIt Keyboard.")
        step(2, "Tap JustSayIt Keyboard in that list and turn on Allow Full Access.")
        step(3, "In any app, hold the globe key and choose JustSayIt. Tap its mic once: the app opens, then swipe back. From then on the mic works without leaving your app.")
      }
      Button {
        if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
      } label: { Label("Open iPhone Settings", systemImage: "gearshape") }
        .buttonStyle(PillButtonStyle())
      Divider()
      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text("Close the mic session after").font(Theme.font(15)).foregroundStyle(Theme.ink)
          Text("Without dictation. The mic is live meanwhile (orange dot).").font(Theme.font(12)).foregroundStyle(Theme.ink3)
        }
        Spacer()
        Picker("Timeout", selection: Binding(get: { settings.sessionMinutes }, set: { settings.sessionMinutes = $0 })) {
          ForEach([1, 5, 15, 30, 60], id: \.self) { Text("\($0) min").tag($0) }
        }
        .labelsHidden()
      }
      Divider()
      VStack(alignment: .leading, spacing: 6) {
        Text("Try it").font(Theme.font(15, .semibold)).foregroundStyle(Theme.ink)
        TextField("Tap here, then switch to the JustSayIt keyboard", text: $tryText, axis: .vertical)
          .focused($tryFocused)
          .accessibilityIdentifier("tryField")
          .font(Theme.font(16)).padding(12).frame(minHeight: 60, alignment: .topLeading)
          .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.field))
      }
    }
  }

  private func step(_ n: Int, _ text: String) -> some View {
    HStack(alignment: .top, spacing: 10) {
      Text("\(n)").font(Theme.font(13, .bold)).foregroundStyle(.white)
        .frame(width: 22, height: 22).background(Circle().fill(Theme.blue))
      Text(text).font(Theme.font(14)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
    }
  }

  private var results: some View {
    section("Results") {
      Toggle(isOn: Binding(get: { settings.autoCopy }, set: { settings.autoCopy = $0 })) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Copy to clipboard automatically").font(Theme.font(15)).foregroundStyle(Theme.ink)
          Text("Every result made in the app, so you can paste it anywhere.").font(Theme.font(12)).foregroundStyle(Theme.ink3)
        }
      }
      Divider()
      Button(role: .destructive) { confirmClear = true } label: {
        Label("Clear history (\(model.history.count))", systemImage: "trash").font(Theme.font(15))
      }
      .disabled(model.history.isEmpty)
      .confirmationDialog("Delete all saved results?", isPresented: $confirmClear, titleVisibility: .visible) {
        Button("Delete all", role: .destructive) { model.clearHistory() }
      }
    }
  }

  private var about: some View {
    section("About") {
      HStack(spacing: 12) {
        LogoMark(size: 40)
        VStack(alignment: .leading, spacing: 2) {
          Text("JustSayIt").font(Theme.font(16, .semibold)).foregroundStyle(Theme.ink)
          Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""))")
            .font(Theme.font(13)).foregroundStyle(Theme.ink2)
        }
      }
      Text("No account, no analytics. Recordings are never saved. API keys stay in the iPhone Keychain.")
        .font(Theme.font(13)).foregroundStyle(Theme.ink2)
    }
  }
}

// MARK: - model download

struct ModelDownloadView: View {
  @EnvironmentObject var model: AppModel
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(spacing: 20) {
      Spacer(minLength: 20)
      LogoMark(size: 72)
      Text(model.speechInstalled ? "On-device model is ready" : "Download the on-device model")
        .font(Theme.font(26, .bold)).foregroundStyle(Theme.ink).multilineTextAlignment(.center)
      Text(model.speechInstalled
           ? "Dictation can now run without internet."
           : "SenseVoice and a voice detector, about \(ByteCountFormatter.string(fromByteCount: ModelFiles.speechDownloadBytes, countStyle: .file)). Once downloaded, your voice never leaves the phone. Best on Wi-Fi.")
        .font(Theme.font(16)).foregroundStyle(Theme.ink2).multilineTextAlignment(.center).padding(.horizontal, 28)

      VStack(spacing: 10) {
        switch model.downloadStatus {
        case .downloading(let progress, let detail):
          ProgressView(value: progress).tint(Theme.blue)
          HStack {
            Text(detail).font(Theme.font(13)).foregroundStyle(Theme.ink2)
            Spacer()
            Text("\(Int(progress * 100))%").font(Theme.font(13, .semibold)).monospacedDigit().foregroundStyle(Theme.ink)
          }
          Button("Cancel") { model.cancelDownload() }.buttonStyle(PillButtonStyle())
        case .loading:
          ProgressView("Checking files…")
        case .error(let text):
          Text(text).font(Theme.font(14)).foregroundStyle(Theme.danger).multilineTextAlignment(.center)
          Button("Try again") { model.downloadSpeechModel() }.buttonStyle(PillButtonStyle(filled: true))
        case .ready where model.speechInstalled:
          Label("Installed", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.greenText).font(Theme.font(16, .semibold))
          Button("Use it now") { Settings.shared.mode = .onDevice; dismiss() }.buttonStyle(PillButtonStyle(filled: true))
        default:
          if model.speechInstalled {
            Label("Installed", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.greenText).font(Theme.font(16, .semibold))
            Button("Use it now") { Settings.shared.mode = .onDevice; dismiss() }.buttonStyle(PillButtonStyle(filled: true))
          } else {
            Button("Download") { model.downloadSpeechModel() }.buttonStyle(PillButtonStyle(filled: true))
          }
        }
      }
      .padding(18).card().padding(.horizontal, 20)

      Text("Checked with a fixed fingerprint (SHA-256) before it is used.")
        .font(Theme.font(12)).foregroundStyle(Theme.ink3)
      Spacer()
      Button("Not now") { dismiss() }.font(Theme.font(15)).foregroundStyle(Theme.ink2).padding(.bottom, 16)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Theme.page.ignoresSafeArea())
    .task {
      #if DEBUG
      if DebugArgs.screen == "download", !model.speechInstalled { model.downloadSpeechModel() }
      #endif
    }
  }
}

// MARK: - keyboard session hand-off

/// Shown when the keyboard opened the app: the session is on, now go back.
struct SessionHandoffView: View {
  @EnvironmentObject var model: AppModel

  var body: some View {
    VStack(spacing: 22) {
      Spacer()
      ZStack {
        Circle().fill((model.sessionActive ? Theme.green : Theme.danger).opacity(0.15)).frame(width: 120, height: 120)
        Image(systemName: model.sessionActive ? "mic.fill" : "mic.slash.fill")
          .font(.system(size: 48)).foregroundStyle(model.sessionActive ? Theme.greenText : Theme.danger)
      }
      Text(model.sessionActive ? "Mic is ready" : "Could not start").font(Theme.font(30, .bold)).foregroundStyle(Theme.ink)
      if model.sessionActive {
        VStack(spacing: 10) {
          Text("Now swipe back to the app you were typing in.").font(Theme.font(18, .medium)).foregroundStyle(Theme.ink).multilineTextAlignment(.center)
          Text("Swipe right along the bottom edge of the screen, or tap the small back link at the top left. Then tap the mic on the keyboard to talk. No more app switching.")
            .font(Theme.font(15)).foregroundStyle(Theme.ink2).multilineTextAlignment(.center)
        }
        .padding(.horizontal, 32)
        HStack(spacing: 8) {
          Image(systemName: "arrow.left").font(.system(size: 22, weight: .semibold))
          Text("Swipe back").font(Theme.font(17, .semibold))
        }
        .foregroundStyle(Theme.blueText).padding(.top, 8)
      } else if let n = model.notice {
        Text(n).font(Theme.font(15)).foregroundStyle(Theme.ink2).multilineTextAlignment(.center).padding(.horizontal, 32)
      }
      Spacer()
      VStack(spacing: 8) {
        if let end = model.sessionEnds {
          Text("The mic stays on for \(model.settings.sessionMinutes) min after your last dictation (until \(end.formatted(date: .omitted, time: .shortened))). iOS shows an orange dot while it is on.")
            .font(Theme.font(12)).foregroundStyle(Theme.ink3).multilineTextAlignment(.center).padding(.horizontal, 32)
        }
        HStack(spacing: 12) {
          Button("Stay in JustSayIt") { model.showSessionHandoff = false }.buttonStyle(PillButtonStyle())
          if model.sessionActive { Button("End session") { model.endSession() }.buttonStyle(PillButtonStyle(danger: true)) }
        }
      }
      .padding(.bottom, 20)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Theme.page.ignoresSafeArea())
  }
}
