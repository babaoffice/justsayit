import AppKit
import JSICore
import SwiftUI

// The Plan page: three plan cards on top (Free, Your key, Cloud), then only the settings the plan in use needs.
// Everything is read and written through `ModelConfig`; API keys only through its Keychain functions. The preview hands in
// a ModelConfig on a private UserDefaults suite and keeps keys in memory, so it never touches the real settings.

// MARK: - connection test

/// What the Test button checks.
enum TestTarget: Hashable {
  /// A provider's speech-to-text endpoint (Cloud API mode).
  case speech(ModelProvider)
  /// The user's own server (Server mode).
  case server
  /// A provider's chat endpoint, used for tidy-up.
  case cleanup(ModelProvider)
}

/// Runs one connection test with the saved settings. On success return a short detail ("OK · 420 ms"); an empty string
/// makes the page print "OK" with the time it measured itself. On failure throw / return the reason in plain words.
typealias ConnectionTester = (TestTarget) async -> Result<String, Error>

enum ConnectionTestError: LocalizedError {
  case notConnected
  var errorDescription: String? { "Not connected yet" }
}

enum TestOutcome: Equatable {
  case running
  case ok(String)
  case failed(String)
  /// The engine isn't wired in yet (neutral grey, not a red error).
  case unavailable(String)
}

/// Which Keychain item: a provider's key, or the one for Server mode.
enum KeyAccount: Hashable {
  case provider(ModelProvider)
  case server
  var raw: String {
    switch self {
    case .provider(let p): return p.rawValue
    case .server: return ModelConfig.serverKeyAccount
    }
  }
}

@MainActor
final class ModelsModel: ObservableObject {
  let config: ModelConfig
  /// False in the preview: keys stay in memory, the Keychain is never read or written.
  let live: Bool
  let onTest: ConnectionTester
  @Published private(set) var outcomes: [TestTarget: TestOutcome] = [:]
  private var memoryKeys: [String: String] = [:]
  /// Which keys are saved, filled in off the main thread (the page never reads the Keychain while drawing).
  @Published private var savedFlags: [String: Bool] = [:]

  init(config: ModelConfig, live: Bool, onTest: @escaping ConnectionTester) {
    self.config = config
    self.live = live
    self.onTest = onTest
    if !live, CommandLine.arguments.contains("--preview-keysaved") {   // preview only
      for p in ModelProvider.allCases { memoryKeys[p.rawValue] = "sk-preview" }
    }
    if live { refreshSavedFlags() }
  }

  /// Asks the Keychain (attributes only, no key data, no dialog) on a background thread, then redraws.
  private func refreshSavedFlags() {
    let accounts = ModelProvider.allCases.map(\.rawValue) + [ModelConfig.serverKeyAccount]
    Task.detached(priority: .userInitiated) { [weak self] in
      var flags: [String: Bool] = [:]
      for a in accounts { flags[a] = APIKeyStore.exists(service: ModelConfig.keychainService, account: a) }
      guard let self else { return }
      await self.mergeSavedFlags(flags)
    }
  }

  private func mergeSavedFlags(_ flags: [String: Bool]) { savedFlags.merge(flags) { _, new in new } }

  func hasKey(_ a: KeyAccount) -> Bool {
    live ? (savedFlags[a.raw] ?? false) : memoryKeys[a.raw] != nil
  }

  /// Saves (or, with an empty key, removes) the key. False = the Keychain refused and nothing changed.
  @discardableResult
  func setKey(_ key: String?, for a: KeyAccount) -> Bool {
    let k = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    var ok = true
    if live {
      switch a {
      case .provider(let p): ok = config.setAPIKey(k, for: p)
      case .server: ok = config.setServerKey(k)
      }
      if ok { savedFlags[a.raw] = !k.isEmpty }
    } else {
      memoryKeys[a.raw] = k.isEmpty ? nil : k
    }
    objectWillChange.send()
    return ok
  }

  func outcome(_ t: TestTarget) -> TestOutcome? { outcomes[t] }
  func clear(_ t: TestTarget) { if outcomes[t] != .running { outcomes[t] = nil } }

  func test(_ t: TestTarget) {
    guard outcomes[t] != .running else { return }
    outcomes[t] = .running
    let start = Date()
    Task { [onTest] in
      let result = await onTest(t)
      let ms = Int(Date().timeIntervalSince(start) * 1000)
      switch result {
      case .success(let detail): outcomes[t] = .ok(detail.isEmpty ? "OK · \(ms) ms" : detail)
      case .failure(let error as ConnectionTestError): outcomes[t] = .unavailable(error.localizedDescription)
      case .failure(let error): outcomes[t] = .failed(error.localizedDescription)
      }
    }
  }
}

// MARK: - page

struct ModelsView: View {
  @EnvironmentObject var model: MainModel
  /// Overrides the connection test (MainWindow.swift passes none). Default: the real engine test when the window is live,
  /// a "Not connected yet" placeholder in the preview (which has no real keys).
  var onTest: ConnectionTester?

  static let notConnected: ConnectionTester = { _ in .failure(ConnectionTestError.notConnected) }

  /// The engine's test (`CloudModels.swift`), run with the saved settings.
  static func engineTester(_ config: ModelConfig) -> ConnectionTester {
    { target in
      switch target {
      case .speech(let p): return await config.testConnection(.speech, target: .provider(p))
      case .server: return await config.testConnection(.speech, target: .server)
      case .cleanup(let p): return await config.testConnection(.cleanup, target: .provider(p))
      }
    }
  }

  var body: some View {
    ModelsContent(config: model.config, live: model.live, center: model.plan, openSettings: { model.page = .settings },
                  onTest: onTest ?? (model.live ? Self.engineTester(model.config) : Self.notConnected))
  }
}

private struct ModelsContent: View {
  @ObservedObject var config: ModelConfig
  @ObservedObject private var entitlements: Entitlements
  @StateObject private var vm: ModelsModel
  let center: PlanCenter
  let openSettings: () -> Void

  init(config: ModelConfig, live: Bool, center: PlanCenter, openSettings: @escaping () -> Void, onTest: @escaping ConnectionTester) {
    self.config = config
    self.entitlements = config.entitlements
    self.center = center
    self.openSettings = openSettings
    _vm = StateObject(wrappedValue: ModelsModel(config: config, live: live, onTest: onTest))
  }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          PageHeader(title: "Plan", subtitle: entitlements.planStatus.subtitle)
          PlanCardsRow(config: config, onUpgrade: { center.showUpgrade($0) })
            .padding(.top, 4)
          settings.id("mode-settings")
        }
        .environmentObject(vm)
        .padding(.horizontal, 28)
        .padding(.top, 44)
        .padding(.bottom, 28)
        .frame(maxWidth: 1040)
        .frame(maxWidth: .infinity)
      }
      .onAppear {
        // Preview only (`--preview-window models --preview-scroll=cleanup`).
        if !vm.live, let id = LanguageSettingsView.previewArg("--preview-scroll=") {
          DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { proxy.scrollTo(id, anchor: .top) }
        }
      }
    }
  }

  /// "Settings for ...": only what the plan in use needs.
  private var settings: some View {
    let using = config.effectivePlan
    return SettingsCard {
      SectionHeader(symbol: "slider.horizontal.3", title: "Settings for \(using.shortName)", titleRole: .section)
      switch using {
      case .local:
        HStack(alignment: .center, spacing: 12) {
          Label("Speech and tidy-up run on this Mac.", systemImage: "laptopcomputer").textRole(.body, color: Theme.ink2)
          Spacer(minLength: 8)
          Button("Languages", action: openSettings).buttonStyle(PillButtonStyle(kind: .neutral))
            .accessibilityLabel("Language settings")
        }
      case .managed:
        HStack(alignment: .center, spacing: 12) {
          Label("Speech and tidy-up are handled for you", systemImage: "checkmark.seal.fill").textRole(.body, color: Theme.ink2)
          Spacer(minLength: 8)
          if let text = entitlements.licenceText, let url = LicenseService.portalURL(licence: text), entitlements.licence?.customer != nil {
            Button("Manage") { if vm.live { NSWorkspace.shared.open(url) } }.buttonStyle(PillButtonStyle(kind: .neutral))
              .accessibilityLabel("Manage subscription")
          }
        }
      case .byok:
        byokSettings
      }
    }
  }

  @ViewBuilder private var byokSettings: some View {
    HStack(alignment: .center, spacing: 12) {
      Text("Speech").textRole(.support, color: Theme.ink2, weight: .semibold)
      Spacer(minLength: 8)
      ThemeSegmented(options: [(RecognitionMode.cloudAPI, "Cloud API"), (RecognitionMode.server, "Your server")],
                     selection: Binding(get: { config.byokMode }, set: { config.byokMode = $0 }), width: 240)
    }
    if config.byokMode == .server {
      ServerFields()
    } else {
      ProviderGrid(providers: ModelProvider.allCases.filter(\.supportsSpeech), selection: config.speechProvider) {
        config.speechProvider = $0
      }
      ProviderFields(provider: config.speechProvider, purpose: .speech)
        .id("speech-\(config.speechProvider.rawValue)")
    }
    ThemeDivider()
    CleanupSettings(config: config).id("cleanup")
  }
}

// MARK: - tidy-up

private struct CleanupSettings: View {
  @ObservedObject var config: ModelConfig

  private var chosen: ModelProvider? {
    if case .provider(let p) = config.cleanup { return p }
    return nil
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Tidy-up").textRole(.support, color: Theme.ink2, weight: .semibold)
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 160), spacing: 10)], alignment: .leading, spacing: 10) {
        ProviderTile(label: "This Mac", caption: "Default", selected: chosen == nil, action: { config.cleanup = .local }) {
          Image(systemName: "laptopcomputer")
            .font(.system(size: 21, weight: .regular))
            .foregroundStyle(chosen == nil ? Theme.blueText : Theme.ink)
        }
        ForEach(ModelProvider.allCases.filter(\.supportsCleanup)) { p in
          ProviderTile(label: p.label, selected: chosen == p, action: { config.cleanup = .provider(p) }) {
            ProviderLogo(provider: p, size: 26, color: chosen == p ? Theme.blueText : Theme.ink)
          }
        }
      }
      if let p = chosen {
        Label("Only text is sent, never audio.", systemImage: "arrow.up.forward.circle")
          .textRole(.support, color: Theme.ink2)
        ProviderFields(provider: p, purpose: .cleanup)
          .id("cleanup-\(p.rawValue)")
      }
    }
  }
}

// MARK: - provider grid and fields

private struct ProviderGrid: View {
  let providers: [ModelProvider]
  let selection: ModelProvider
  let choose: (ModelProvider) -> Void

  var body: some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 160), spacing: 10)], alignment: .leading, spacing: 10) {
      ForEach(providers) { p in
        ProviderTile(label: p.label, selected: selection == p, action: { choose(p) }) {
          ProviderLogo(provider: p, size: 26, color: selection == p ? Theme.blueText : Theme.ink)
        }
      }
    }
  }
}

private enum FieldPurpose { case speech, cleanup }

/// API key, base URL, model and Test for one provider. Base URL and model are saved as you type (empty = the default,
/// shown as the placeholder); the key is saved with Save / Return, and then only shown as "Saved in Keychain".
private struct ProviderFields: View {
  let provider: ModelProvider
  let purpose: FieldPurpose
  @EnvironmentObject private var vm: ModelsModel
  @State private var baseURL = ""
  @State private var modelName = ""

  private var target: TestTarget { purpose == .speech ? .speech(provider) : .cleanup(provider) }
  private var defaultModel: String { purpose == .speech ? provider.defaultSpeechModel : provider.defaultCleanupModel }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      KeyField(account: .provider(provider), optional: !provider.needsKey, target: target,
               hint: "Stored in your Keychain.")
      FieldRow(label: "Base URL") {
        ThemeField(placeholder: provider.defaultBaseURL.isEmpty ? "https://your-host/v1" : provider.defaultBaseURL, text: $baseURL)
          .onChange(of: baseURL) { _, v in
            let t = v.trimmingCharacters(in: .whitespaces)
            guard (t.isEmpty ? provider.defaultBaseURL : t) != vm.config.baseURL(provider) else { return }   // nothing changed (the initial fill)
            vm.config.setBaseURL(t, for: provider)
            vm.clear(target)
          }
      }
      FieldRow(label: "Model") {
        ThemeField(placeholder: defaultModel.isEmpty ? (provider == .doubao ? "Your endpoint ID" : "Model name") : defaultModel, text: $modelName)
          .onChange(of: modelName) { _, v in
            let t = v.trimmingCharacters(in: .whitespaces)
            let current = purpose == .speech ? vm.config.speechModel(provider) : vm.config.cleanupModel(provider)
            guard (t.isEmpty ? defaultModel : t) != current else { return }
            if purpose == .speech { vm.config.setSpeechModel(t, for: provider) } else { vm.config.setCleanupModel(t, for: provider) }
            vm.clear(target)
          }
      }
      TestRow(target: target)
    }
    .onAppear {
      let url = vm.config.baseURL(provider)
      baseURL = url == provider.defaultBaseURL ? "" : url
      let m = purpose == .speech ? vm.config.speechModel(provider) : vm.config.cleanupModel(provider)
      modelName = m == defaultModel ? "" : m
    }
  }
}

private struct ServerFields: View {
  @EnvironmentObject private var vm: ModelsModel
  @State private var url = ""
  @State private var modelName = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      FieldRow(label: "Server URL") {
        ThemeField(placeholder: "http://192.168.1.10:8000/v1", text: $url)
          .onChange(of: url) { _, v in
            let t = v.trimmingCharacters(in: .whitespaces)
            guard t != vm.config.serverURL else { return }
            vm.config.serverURL = t
            vm.clear(.server)
          }
      }
      FieldRow(label: "Model") {
        ThemeField(placeholder: "whisper-1", text: $modelName)
          .onChange(of: modelName) { _, v in
            let t = v.trimmingCharacters(in: .whitespaces)
            guard t != vm.config.speechModel(.compatible) else { return }
            vm.config.setSpeechModel(t, for: .compatible)   // the server's model name (ModelConfig.serverSpeechModel)
            vm.clear(.server)
          }
      }
      KeyField(account: .server, optional: true, target: .server,
               hint: "Only if your server asks. Stored in your Keychain.")
      TestRow(target: .server)
    }
    .onAppear {
      url = vm.config.serverURL
      modelName = vm.config.speechModel(.compatible)
    }
  }
}

/// The API key row. Nothing secret is ever shown: once saved it reads "Saved in Keychain" with Replace and Remove.
private struct KeyField: View {
  let account: KeyAccount
  let optional: Bool
  let target: TestTarget
  let hint: String
  @EnvironmentObject private var vm: ModelsModel
  @State private var draft = ""
  @State private var replacing = false
  @State private var keyError: String?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var saved: Bool { vm.hasKey(account) }

  var body: some View {
    FieldRow(label: optional ? "API key (optional)" : "API key", hint: hint) {
      if saved && !replacing {
        HStack(spacing: 10) {
          Label("Saved in Keychain", systemImage: "checkmark.circle.fill")
            .textRole(.support, color: Theme.greenText, weight: .medium)
          Spacer(minLength: 8)
          Button("Replace") { withAnimation(reduceMotion ? nil : Theme.feedback) { replacing = true } }
            .buttonStyle(PillButtonStyle(kind: .neutral))
          Button("Remove") {
            if vm.setKey(nil, for: account) { keyError = nil; vm.clear(target) } else { keyError = "Couldn't remove the key" }
          }
            .buttonStyle(PillButtonStyle(kind: .danger))
        }
        .frame(minHeight: 32)
        errorLine
      } else {
        HStack(spacing: 8) {
          ThemeField(placeholder: "Paste your key", text: $draft, secure: true, onSubmit: save)
          if replacing {
            Button("Cancel") { draft = ""; keyError = nil; withAnimation(reduceMotion ? nil : Theme.feedback) { replacing = false } }
              .buttonStyle(PillButtonStyle(kind: .neutral))
          }
          Button("Save", action: save)
            .buttonStyle(PillButtonStyle(kind: .primary, filled: true))
            .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        errorLine
      }
    }
  }

  @ViewBuilder private var errorLine: some View {
    if let keyError {
      Label(keyError, systemImage: "exclamationmark.triangle.fill")
        .textRole(.support, color: Theme.danger, weight: .medium)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  private func save() {
    guard !draft.trimmingCharacters(in: .whitespaces).isEmpty else { return }
    // A failed save keeps what was typed and the old key (if any) as it was.
    guard vm.setKey(draft, for: account) else { keyError = "Couldn't save the key"; return }
    keyError = nil
    vm.clear(target)
    draft = ""
    withAnimation(reduceMotion ? nil : Theme.feedback) { replacing = false }
  }
}

/// "Test" and its result, inline: a green "OK · 420 ms" or the error in red.
private struct TestRow: View {
  let target: TestTarget
  @EnvironmentObject private var vm: ModelsModel

  var body: some View {
    let outcome = vm.outcome(target)
    HStack(spacing: 10) {
      Button { vm.test(target) } label: { Label("Test", systemImage: "bolt.horizontal") }
        .buttonStyle(PillButtonStyle(kind: .primary))
        .disabled(outcome == .running)
      switch outcome {
      case .none: EmptyView()
      case .running:
        HStack(spacing: 6) {
          ProgressView().controlSize(.small)
          Text("Testing…").textRole(.support, color: Theme.ink2)
        }
      case .ok(let text):
        Label(text, systemImage: "checkmark.circle.fill").textRole(.support, color: Theme.greenText, weight: .medium)
      case .failed(let text):
        Label(text, systemImage: "exclamationmark.triangle.fill").textRole(.support, color: Theme.danger, weight: .medium)
          .fixedSize(horizontal: false, vertical: true)
      case .unavailable(let text):
        Label(text, systemImage: "info.circle").textRole(.support, color: Theme.ink3, weight: .medium)
      }
      Spacer(minLength: 0)
    }
    .padding(.leading, FieldRow<EmptyView>.labelWidth + 12)
    .animation(.easeOut(duration: 0.18), value: outcome)
  }
}

/// A label on the left and the control on the right; an optional hint under the control.
private struct FieldRow<Content: View>: View {
  static var labelWidth: CGFloat { 124 }
  let label: String
  var hint: String?
  @ViewBuilder var content: Content

  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      Text(label)
        .textRole(.support, color: Theme.ink2, weight: .semibold)
        .frame(width: Self.labelWidth, height: 32, alignment: .leading)
      VStack(alignment: .leading, spacing: 5) {
        content
        if let hint {
          Text(hint).textRole(.support, color: Theme.ink3).fixedSize(horizontal: false, vertical: true)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

/// A text field in the app's look: a soft fill, a blue edge while it has focus.
struct ThemeField: View {
  let placeholder: String
  @Binding var text: String
  var secure = false
  var onSubmit: (() -> Void)?
  @FocusState private var focused: Bool

  var body: some View {
    Group {
      if secure {
        SecureField(placeholder, text: $text).onSubmit { onSubmit?() }
      } else {
        TextField(placeholder, text: $text).onSubmit { onSubmit?() }
      }
    }
    .textFieldStyle(.plain)
    .textRole(.body)
    .focused($focused)
    .padding(.horizontal, 10)
    .frame(height: 32)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.field))
    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
      .stroke(focused ? Theme.blue : Theme.border, lineWidth: focused ? 1.5 : 1))
  }
}
