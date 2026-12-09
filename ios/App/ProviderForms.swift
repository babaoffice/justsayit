import JSICore
import SwiftUI

/// An API key field: saved to the Keychain as you type or paste (never to UserDefaults).
struct APIKeyField: View {
  @EnvironmentObject var settings: Settings
  let provider: ModelProvider
  @State private var text = ""
  @State private var loaded = false

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      SecureField(provider.needsKey ? "API key" : "API key (optional)", text: $text)
        .textContentType(.password)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .font(Theme.font(16, .regular))
        .padding(.horizontal, 12).frame(minHeight: 44)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.field))
        .onChange(of: text) { _, v in
          guard loaded else { return }
          settings.setAPIKey(v, for: provider)
        }
      HStack(spacing: 6) {
        Image(systemName: settings.hasKey(provider) ? "lock.fill" : "lock.open")
        Text(settings.hasKey(provider) ? "Saved in the iPhone Keychain" : "Stored only in the iPhone Keychain")
      }
      .font(Theme.font(12)).foregroundStyle(settings.hasKey(provider) ? Theme.greenText : Theme.ink3)
    }
    .onAppear { text = settings.apiKey(provider) ?? ""; DispatchQueue.main.async { loaded = true } }
    .id(provider)  // a new field (and a fresh Keychain read) per provider
    .onChange(of: provider) { _, _ in loaded = false; text = settings.apiKey(provider) ?? ""; DispatchQueue.main.async { loaded = true } }
  }
}

struct LabeledField: View {
  let title: String
  let placeholder: String
  @Binding var text: String
  var keyboard: UIKeyboardType = .default

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title).font(Theme.font(12, .semibold)).foregroundStyle(Theme.ink3)
      TextField(placeholder, text: $text)
        .keyboardType(keyboard)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .font(Theme.font(16))
        .padding(.horizontal, 12).frame(minHeight: 44)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.field))
    }
  }
}

/// Provider + key + model (+ address for "OpenAI compatible") for speech, with a Test connection button.
struct SpeechProviderForm: View {
  @EnvironmentObject var settings: Settings
  @State private var testing = false
  @State private var testResult: Result<String, CloudError>?

  var body: some View {
    let p = settings.speechProvider
    VStack(alignment: .leading, spacing: 14) {
      Picker("Provider", selection: Binding(get: { settings.speechProvider }, set: { settings.speechProvider = $0; testResult = nil })) {
        ForEach(ModelProvider.speechProviders) { Text($0 == .compatible ? "Custom" : $0.label).tag($0) }
      }
      .pickerStyle(.segmented)
      if p == .compatible {
        LabeledField(title: "SERVER ADDRESS", placeholder: "https://your-server/v1",
                     text: Binding(get: { settings.baseURL(p) }, set: { settings.setBaseURL($0, for: p) }), keyboard: .URL)
      }
      APIKeyField(provider: p)
      LabeledField(title: "SPEECH MODEL", placeholder: p.defaultSpeechModel.isEmpty ? "whisper-1" : p.defaultSpeechModel,
                   text: Binding(get: { settings.speechModel(p) }, set: { settings.setSpeechModel($0, for: p) }))
      HStack {
        Button {
          testing = true; testResult = nil
          let ep = settings.speechEndpoint()
          Task {
            let r = await CloudClient().testSpeech(endpoint: ep)
            testResult = r; testing = false
          }
        } label: { Text(testing ? "Testing…" : "Test connection") }
          .buttonStyle(PillButtonStyle())
          .disabled(testing)
        if let r = testResult {
          switch r {
          case .success(let s): Label(s, systemImage: "checkmark.circle.fill").font(Theme.font(13)).foregroundStyle(Theme.greenText)
          case .failure(let e): Text(e.errorDescription ?? "failed").font(Theme.font(13)).foregroundStyle(Theme.danger).lineLimit(2)
          }
        }
      }
    }
  }
}

/// Cloud tidy-up: style, provider, key and model.
struct TidyForm: View {
  @EnvironmentObject var settings: Settings
  @State private var testing = false
  @State private var testResult: Result<String, CloudError>?

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Picker("Style", selection: Binding(get: { settings.tidyStyle == .off || settings.tidyProvider == nil ? TidyStyle.off : settings.tidyStyle },
                                         set: { new in
                                           settings.tidyStyle = new
                                           if new != .off && settings.tidyProvider == nil { settings.tidyProvider = settings.speechProvider }
                                         })) {
        ForEach(TidyStyle.allCases) { Text($0.title).tag($0) }
      }
      .pickerStyle(.segmented)
      Text(settings.tidyStyle == .off || settings.tidyProvider == nil ? TidyStyle.off.detail : settings.tidyStyle.detail)
        .font(Theme.font(13)).foregroundStyle(Theme.ink2)
      if settings.tidyStyle != .off, let p = settings.tidyProvider {
        HStack {
          Text("Provider").font(Theme.font(15)).foregroundStyle(Theme.ink)
          Spacer()
          Picker("Provider", selection: Binding(get: { p }, set: { settings.tidyProvider = $0; testResult = nil })) {
            ForEach(ModelProvider.allCases) { Text($0.label).tag($0) }
          }
          .labelsHidden()
        }
        if p == .compatible {
          LabeledField(title: "SERVER ADDRESS", placeholder: "https://your-server/v1",
                       text: Binding(get: { settings.baseURL(p) }, set: { settings.setBaseURL($0, for: p) }), keyboard: .URL)
        }
        APIKeyField(provider: p)
        LabeledField(title: "CHAT MODEL", placeholder: p.defaultCleanupModel.isEmpty ? "model name" : p.defaultCleanupModel,
                     text: Binding(get: { settings.cleanupModel(p) }, set: { settings.setCleanupModel($0, for: p) }))
        HStack {
          Button {
            testing = true; testResult = nil
            let ep = settings.tidyEndpoint(p)
            Task { testResult = await CloudClient().testCleanup(endpoint: ep); testing = false }
          } label: { Text(testing ? "Testing…" : "Test connection") }
            .buttonStyle(PillButtonStyle()).disabled(testing)
          if let r = testResult {
            switch r {
            case .success(let s): Label(s, systemImage: "checkmark.circle.fill").font(Theme.font(13)).foregroundStyle(Theme.greenText)
            case .failure(let e): Text(e.errorDescription ?? "failed").font(Theme.font(13)).foregroundStyle(Theme.danger).lineLimit(2)
            }
          }
        }
      }
    }
  }
}
