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
  static let shared = ModelConfig(defaults: .standard, entitlements: .shared)

  private let defaults: UserDefaults
  /// What this copy may use: Cloud API and Your server need the paid key unlock (or a beta build). See Entitlements.swift.
  /// A config on its own UserDefaults suite (the preview, the self-checks) gets entitlements on that same suite.
  let entitlements: Entitlements
  init(defaults: UserDefaults = .standard, entitlements: Entitlements? = nil) {
    self.defaults = defaults
    self.entitlements = entitlements ?? Entitlements(defaults: defaults)
  }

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

  /// Cached after the first read (see `APIKeyStore`), so this is cheap. The first read of a key can reach the Keychain:
  /// call it off the main thread (`cloudPlanInBackground` does).
  func apiKey(_ p: ModelProvider) -> String? { APIKeyStore.cachedRead(service: Self.keychainService, account: p.rawValue) }
  /// False when the Keychain refused the change (the old key, if any, is still there).
  @discardableResult
  func setAPIKey(_ key: String?, for p: ModelProvider) -> Bool { store(key, account: p.rawValue) }
  /// The key for server mode is stored under this account.
  static let serverKeyAccount = "server"
  var serverKey: String? { APIKeyStore.cachedRead(service: Self.keychainService, account: Self.serverKeyAccount) }
  @discardableResult
  func setServerKey(_ key: String?) -> Bool { store(key, account: Self.serverKeyAccount) }

  private func store(_ key: String?, account: String) -> Bool {
    objectWillChange.send()
    let k = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let status = k.isEmpty ? APIKeyStore.delete(service: Self.keychainService, account: account)
                           : APIKeyStore.write(k, service: Self.keychainService, account: account)
    return status == errSecSuccess
  }
}

/// Generic-password Keychain items, this device only.
///
/// Reads never show a system dialog (`kSecUseAuthenticationUIFail`): an item this app may not open silently counts as
/// "no key", so a dictation falls back to this Mac instead of waiting on a prompt. Keys are cached in memory after the first
/// read; `write` / `delete` refresh the cache, so a key saved on the Models page is used by the next dictation.
enum APIKeyStore {
  enum ReadResult: Equatable { case value(String), missing, blocked }

  private static let lock = NSLock()
  /// "service|account" -> key; "" = known to be missing. Blocked reads are not cached (the next dictation tries again).
  nonisolated(unsafe) private static var cache: [String: String] = [:]
  private static func ck(_ service: String, _ account: String) -> String { service + "|" + account }

  private static func base(_ service: String, _ account: String) -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
  }

  /// One Keychain read, no dialog. Blocking: not for the main thread.
  static func read(service: String, account: String) -> ReadResult {
    var q = base(service, account)
    q[kSecReturnData as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
    var out: AnyObject?
    switch SecItemCopyMatching(q as CFDictionary, &out) {
    case errSecSuccess:
      guard let d = out as? Data, let s = String(data: d, encoding: .utf8) else { return .blocked }
      return .value(s)
    case errSecItemNotFound: return .missing
    default: return .blocked
    }
  }

  /// The key, from memory when it was read or saved before. nil = no key (or the Keychain would have asked the user).
  static func cachedRead(service: String, account: String) -> String? {
    let k = ck(service, account)
    lock.lock(); let hit = cache[k]; lock.unlock()
    if let hit { return hit.isEmpty ? nil : hit }
    switch read(service: service, account: account) {
    case .value(let s):
      lock.lock(); cache[k] = s; lock.unlock()
      return s.isEmpty ? nil : s
    case .missing:
      lock.lock(); cache[k] = ""; lock.unlock()
      return nil
    case .blocked: return nil
    }
  }

  /// Whether an item exists, from its attributes only (the key itself is not read). No dialog. Not for the main thread.
  static func exists(service: String, account: String) -> Bool {
    lock.lock(); let hit = cache[ck(service, account)]; lock.unlock()
    if let hit { return !hit.isEmpty }
    var q = base(service, account)
    q[kSecReturnAttributes as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    q[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
    var out: AnyObject?
    return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess
  }

  /// Updates the item, or adds it when there is none (so a failed save never deletes the old key first).
  /// Runs for a click on Save, so the system may ask the user; that is fine here.
  static func write(_ value: String, service: String, account: String) -> OSStatus {
    let attrs: [String: Any] = [kSecValueData as String: Data(value.utf8),
                                kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
    var status = SecItemUpdate(base(service, account) as CFDictionary, attrs as CFDictionary)
    if status == errSecItemNotFound {
      status = SecItemAdd(base(service, account).merging(attrs) { a, _ in a } as CFDictionary, nil)
    }
    if status == errSecSuccess { lock.lock(); cache[ck(service, account)] = value; lock.unlock() }
    return status
  }

  /// A missing item counts as removed.
  static func delete(service: String, account: String) -> OSStatus {
    let status = SecItemDelete(base(service, account) as CFDictionary)
    if status == errSecSuccess || status == errSecItemNotFound {
      lock.lock(); cache[ck(service, account)] = ""; lock.unlock()
      return errSecSuccess
    }
    return status
  }
}
