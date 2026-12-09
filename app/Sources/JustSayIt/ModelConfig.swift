import Foundation
import Security

// Where speech is recognised and which model cleans it up. Shared contract between the engine (cloud clients) and the
// Models page (UI). Local stays the default: nothing leaves the Mac unless the user picks another mode.

/// Where recognition runs.
enum RecognitionMode: String, CaseIterable, Identifiable {
  /// On this Mac (SenseVoice + Whisper). Default. Works offline.
  case local
  /// A provider's speech-to-text API with the user's own key. Audio goes straight to the provider.
  case cloudAPI
  /// The user's own server (OpenAI-compatible `/audio/transcriptions`), e.g. a self-hosted Whisper.
  case server

  var id: String { rawValue }
  var title: String {
    switch self {
    case .local: "On this Mac"
    case .cloudAPI: "Cloud API"
    case .server: "Your server"
    }
  }
  var headline: String {
    switch self {
    case .local: "Works offline"
    case .cloudAPI: "Use a provider's model"
    case .server: "Run it on your server"
    }
  }
  var privacyLine: String {
    switch self {
    case .local: "Your voice never leaves this Mac"
    case .cloudAPI: "Audio goes straight to the provider, never through JustSayIt"
    case .server: "Audio goes only to the server you set"
    }
  }
  var costLine: String {
    switch self {
    case .local: "Free. Models already downloaded"
    case .cloudAPI: "Your own API key. Usually a few dollars a month"
    case .server: "Free with your own server"
    }
  }
  var symbol: String {
    switch self {
    case .local: "cpu"
    case .cloudAPI: "cloud"
    case .server: "server.rack"
    }
  }
}

/// A model provider. All are called through the OpenAI-compatible API shape (`/audio/transcriptions`,
/// `/chat/completions`); the user can change the base URL and model names.
enum ModelProvider: String, CaseIterable, Identifiable {
  case openai, groq, gemini, deepseek, openrouter, qwen, glm, doubao, ollama, compatible

  var id: String { rawValue }
  var label: String {
    switch self {
    case .openai: "OpenAI"
    case .groq: "Groq"
    case .gemini: "Gemini"
    case .deepseek: "DeepSeek"
    case .openrouter: "OpenRouter"
    case .qwen: "Qwen"
    case .glm: "Zhipu GLM"
    case .doubao: "Doubao"
    case .ollama: "Ollama"
    case .compatible: "OpenAI compatible"
    }
  }
  /// Offers speech-to-text (`/audio/transcriptions`).
  var supportsSpeech: Bool { [.openai, .groq, .compatible].contains(self) }
  /// Offers chat models for cleanup (`/chat/completions`).
  var supportsCleanup: Bool { true }
  /// False for local runners (Ollama) and custom endpoints, where a key is optional.
  var needsKey: Bool { ![.ollama, .compatible].contains(self) }
  var defaultBaseURL: String {
    switch self {
    case .openai: "https://api.openai.com/v1"
    case .groq: "https://api.groq.com/openai/v1"
    case .gemini: "https://generativelanguage.googleapis.com/v1beta/openai"
    case .deepseek: "https://api.deepseek.com/v1"
    case .openrouter: "https://openrouter.ai/api/v1"
    case .qwen: "https://dashscope-intl.aliyuncs.com/compatible-mode/v1"
    case .glm: "https://open.bigmodel.cn/api/paas/v4"
    case .doubao: "https://ark.cn-beijing.volces.com/api/v3"
    case .ollama: "http://localhost:11434/v1"
    case .compatible: ""
    }
  }
  /// Suggested defaults; the user can type any model name.
  var defaultSpeechModel: String {
    switch self {
    case .openai: "whisper-1"
    case .groq: "whisper-large-v3-turbo"
    default: ""
    }
  }
  var defaultCleanupModel: String {
    switch self {
    case .openai: "gpt-4o-mini"
    case .groq: "llama-3.3-70b-versatile"
    case .gemini: "gemini-2.5-flash"
    case .deepseek: "deepseek-chat"
    case .openrouter: "openai/gpt-4o-mini"
    case .qwen: "qwen-plus"
    case .glm: "glm-4-flash"
    case .doubao: ""  // Doubao needs the user's endpoint id
    case .ollama: "qwen2.5:7b"
    case .compatible: ""
    }
  }
}

/// Where cleanup runs: the local 4B model (default) or a provider.
enum CleanupBackend: Equatable {
  case local
  case provider(ModelProvider)
}

/// The saved choice. Settings live in UserDefaults; API keys only in the Keychain.
final class ModelConfig: ObservableObject {
  static let shared = ModelConfig()

  private let defaults: UserDefaults
  init(defaults: UserDefaults = .standard) { self.defaults = defaults }

  enum Key {
    static let mode = "recognitionMode"             // RecognitionMode raw value
    static let speechProvider = "speechProvider"    // ModelProvider raw value (cloudAPI mode)
    static let cleanupProvider = "cleanupProvider"  // "local" or a ModelProvider raw value
    static let serverURL = "serverURL"              // base URL for server mode, e.g. http://192.168.1.5:8000/v1
    static func baseURL(_ p: ModelProvider) -> String { "providerBaseURL.\(p.rawValue)" }
    static func speechModel(_ p: ModelProvider) -> String { "providerSpeechModel.\(p.rawValue)" }
    static func cleanupModel(_ p: ModelProvider) -> String { "providerCleanupModel.\(p.rawValue)" }
  }

  var mode: RecognitionMode {
    get { RecognitionMode(rawValue: defaults.string(forKey: Key.mode) ?? "") ?? .local }
    set { objectWillChange.send(); defaults.set(newValue.rawValue, forKey: Key.mode) }
  }
  var speechProvider: ModelProvider {
    get { ModelProvider(rawValue: defaults.string(forKey: Key.speechProvider) ?? "").flatMap { $0.supportsSpeech ? $0 : nil } ?? .openai }
    set { objectWillChange.send(); defaults.set(newValue.rawValue, forKey: Key.speechProvider) }
  }
  var cleanup: CleanupBackend {
    get {
      guard let raw = defaults.string(forKey: Key.cleanupProvider), let p = ModelProvider(rawValue: raw) else { return .local }
      return .provider(p)
    }
    set {
      objectWillChange.send()
      switch newValue {
      case .local: defaults.set("local", forKey: Key.cleanupProvider)
      case .provider(let p): defaults.set(p.rawValue, forKey: Key.cleanupProvider)
      }
    }
  }
  var serverURL: String {
    get { defaults.string(forKey: Key.serverURL) ?? "" }
    set { objectWillChange.send(); defaults.set(newValue, forKey: Key.serverURL) }
  }
  func baseURL(_ p: ModelProvider) -> String {
    let v = defaults.string(forKey: Key.baseURL(p)) ?? ""
    return v.isEmpty ? p.defaultBaseURL : v
  }
  func setBaseURL(_ v: String, for p: ModelProvider) { objectWillChange.send(); defaults.set(v, forKey: Key.baseURL(p)) }
  func speechModel(_ p: ModelProvider) -> String {
    let v = defaults.string(forKey: Key.speechModel(p)) ?? ""
    return v.isEmpty ? p.defaultSpeechModel : v
  }
  func setSpeechModel(_ v: String, for p: ModelProvider) { objectWillChange.send(); defaults.set(v, forKey: Key.speechModel(p)) }
  func cleanupModel(_ p: ModelProvider) -> String {
    let v = defaults.string(forKey: Key.cleanupModel(p)) ?? ""
    return v.isEmpty ? p.defaultCleanupModel : v
  }
  func setCleanupModel(_ v: String, for p: ModelProvider) { objectWillChange.send(); defaults.set(v, forKey: Key.cleanupModel(p)) }

  // MARK: API keys (Keychain, this Mac only)

  static let keychainService = "com.kennylim.justsayit.apikey"

  func apiKey(_ p: ModelProvider) -> String? { APIKeyStore.read(service: Self.keychainService, account: p.rawValue) }
  func setAPIKey(_ key: String?, for p: ModelProvider) {
    objectWillChange.send()
    let k = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if k.isEmpty { APIKeyStore.delete(service: Self.keychainService, account: p.rawValue) }
    else { APIKeyStore.write(k, service: Self.keychainService, account: p.rawValue) }
  }
  /// The key for server mode is stored under this account.
  static let serverKeyAccount = "server"
  var serverKey: String? { APIKeyStore.read(service: Self.keychainService, account: Self.serverKeyAccount) }
  func setServerKey(_ key: String?) {
    objectWillChange.send()
    let k = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if k.isEmpty { APIKeyStore.delete(service: Self.keychainService, account: Self.serverKeyAccount) }
    else { APIKeyStore.write(k, service: Self.keychainService, account: Self.serverKeyAccount) }
  }
}

/// Generic-password Keychain items, this device only.
enum APIKeyStore {
  static func read(service: String, account: String) -> String? {
    let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                            kSecAttrAccount as String: account, kSecReturnData as String: true,
                            kSecMatchLimit as String: kSecMatchLimitOne]
    var out: AnyObject?
    guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
    return String(data: d, encoding: .utf8)
  }
  static func write(_ value: String, service: String, account: String) {
    delete(service: service, account: account)
    let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                            kSecAttrAccount as String: account, kSecValueData as String: Data(value.utf8),
                            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
    SecItemAdd(q as CFDictionary, nil)
  }
  static func delete(service: String, account: String) {
    let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                            kSecAttrAccount as String: account]
    SecItemDelete(q as CFDictionary)
  }
}
