import Foundation
import JSICore
import Security

// The saved choices. UserDefaults for settings, the Keychain for API keys (never UserDefaults, never the App Group).
// On iPhone the Cloud API is the main path (the user's own key); on-device SenseVoice is an optional download that
// also serves as the fallback when a cloud call fails.

/// Where speech is recognised.
enum RecognitionMode: String, CaseIterable, Identifiable {
  /// JustSayIt Cloud (US$5 a month, billed yearly): our server recognises and tidies the speech. Needs a licence with "cloud".
  case justsayitCloud
  case cloudAPI, onDevice
  var id: String { rawValue }
  var title: String {
    switch self {
    case .justsayitCloud: "JustSayIt Cloud"
    case .cloudAPI: "Your key"
    case .onDevice: "On this iPhone"
    }
  }
  var detail: String {
    switch self {
    case .justsayitCloud: return "Nothing to set up. Our server recognises your voice and tidies the text. Audio is processed, not stored."
    case .cloudAPI: return "Your own key. Audio goes straight to the provider, never through JustSayIt."
    case .onDevice: return "Works offline. Needs a one-time model download (about 240 MB)."
    }
  }
}

/// A model provider, all called through the OpenAI-compatible API shape (`/audio/transcriptions`, `/chat/completions`).
/// Same list and defaults as the Mac app's ModelConfig.
enum ModelProvider: String, CaseIterable, Identifiable {
  case openai, groq, gemini, deepseek, openrouter, qwen, glm, doubao, compatible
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
    case .compatible: "OpenAI compatible"
    }
  }
  var supportsSpeech: Bool { [.openai, .groq, .compatible].contains(self) }
  var needsKey: Bool { self != .compatible }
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
    case .compatible: ""
    }
  }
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
    case .doubao: ""
    case .compatible: ""
    }
  }
  static var speechProviders: [ModelProvider] { allCases.filter(\.supportsSpeech) }
}

/// How the transcript is tidied up by the cloud model.
enum TidyStyle: String, CaseIterable, Identifiable {
  case off, spoken, written
  var id: String { rawValue }
  var title: String {
    switch self {
    case .off: "Off"
    case .spoken: "Spoken"
    case .written: "Written"
    }
  }
  var detail: String {
    switch self {
    case .off: "Paste the transcript as it is."
    case .spoken: "Fix words and punctuation, drop fillers. Keeps your wording."
    case .written: "Also rewrites it as tidy written text."
    }
  }
}

@MainActor
final class Settings: ObservableObject {
  static let shared = Settings()
  private let d: UserDefaults
  init(defaults: UserDefaults = .standard) { d = defaults }

  enum Key {
    static let onboarded = "onboarded"
    static let mode = "recognitionMode"
    static let licence = "licenceKey"             // the signed licence text (proof of a purchase, not a secret)
    static let speechProvider = "speechProvider"
    static let tidyProvider = "tidyProvider"
    static let tidyStyle = "tidyStyle"
    static let autoCopy = "autoCopy"
    static let sessionMinutes = "sessionMinutes"
    static let fallbackOnDevice = "fallbackOnDevice"
    static func baseURL(_ p: ModelProvider) -> String { "providerBaseURL.\(p.rawValue)" }
    static func speechModel(_ p: ModelProvider) -> String { "providerSpeechModel.\(p.rawValue)" }
    static func cleanupModel(_ p: ModelProvider) -> String { "providerCleanupModel.\(p.rawValue)" }
  }

  private func set(_ v: Any?, _ k: String) { objectWillChange.send(); d.set(v, forKey: k) }

  var onboarded: Bool {
    get { d.bool(forKey: Key.onboarded) }
    set { set(newValue, Key.onboarded) }
  }
  /// Your key (Cloud API) is the default on iPhone, and JustSayIt Cloud when a Cloud licence is saved and no mode was chosen.
  var mode: RecognitionMode {
    get { RecognitionMode(rawValue: d.string(forKey: Key.mode) ?? "") ?? (hasCloud ? .justsayitCloud : .cloudAPI) }
    set { set(newValue.rawValue, Key.mode) }
  }

  // MARK: licence (JustSayIt Cloud)

  var licenceText: String? {
    let t = d.string(forKey: Key.licence)
    return (t?.isEmpty ?? true) ? nil : t
  }
  /// The saved licence when its signature is good, expired or not.
  var licence: LicensePayload? {
    guard let t = licenceText, case .success(let p) = License.verify(t) else { return nil }
    return p
  }
  /// A saved, unexpired licence that includes "cloud".
  var hasCloud: Bool { licence?.grants("cloud") ?? false }
  var licenceExpired: Bool { licence?.isExpired() ?? false }

  /// Saves `text` (a pasted licence or a `justsayit://license?key=` link) when it is valid and not expired. A licence with
  /// "cloud" also switches the recognition to JustSayIt Cloud (unless the phone is set to On this iPhone on purpose).
  @discardableResult
  func setLicence(_ text: String) -> Result<LicensePayload, LicenseError> {
    switch License.verify(text) {
    case .failure(let e): return .failure(e)
    case .success(let p):
      guard !p.isExpired() else { return .failure(.expired) }
      set(License.normalise(text), Key.licence)
      if p.has("cloud"), mode != .onDevice { mode = .justsayitCloud }
      return .success(p)
    }
  }
  func removeLicence() {
    set(nil, Key.licence)
    if d.string(forKey: Key.mode) == RecognitionMode.justsayitCloud.rawValue { set(nil, Key.mode) }   // back to the default
  }
  var speechProvider: ModelProvider {
    get { ModelProvider(rawValue: d.string(forKey: Key.speechProvider) ?? "").flatMap { $0.supportsSpeech ? $0 : nil } ?? .openai }
    set { set(newValue.rawValue, Key.speechProvider) }
  }
  /// nil = no cloud tidy-up.
  var tidyProvider: ModelProvider? {
    get { d.string(forKey: Key.tidyProvider).flatMap(ModelProvider.init(rawValue:)) }
    set { set(newValue?.rawValue, Key.tidyProvider) }
  }
  var tidyStyle: TidyStyle {
    get { TidyStyle(rawValue: d.string(forKey: Key.tidyStyle) ?? "") ?? .spoken }
    set { set(newValue.rawValue, Key.tidyStyle) }
  }
  /// Copy every result to the clipboard (default on).
  var autoCopy: Bool {
    get { d.object(forKey: Key.autoCopy) as? Bool ?? true }
    set { set(newValue, Key.autoCopy) }
  }
  /// Minutes the keyboard session stays open without a dictation (the microphone is live meanwhile).
  var sessionMinutes: Int {
    get { let v = d.integer(forKey: Key.sessionMinutes); return v > 0 ? v : 5 }
    set { set(newValue, Key.sessionMinutes) }
  }
  /// Use the on-device model when a cloud call fails (only if it is downloaded).
  var fallbackOnDevice: Bool {
    get { d.object(forKey: Key.fallbackOnDevice) as? Bool ?? true }
    set { set(newValue, Key.fallbackOnDevice) }
  }

  func baseURL(_ p: ModelProvider) -> String {
    let v = d.string(forKey: Key.baseURL(p)) ?? ""
    return v.isEmpty ? p.defaultBaseURL : v
  }
  func setBaseURL(_ v: String, for p: ModelProvider) { set(v, Key.baseURL(p)) }
  func speechModel(_ p: ModelProvider) -> String {
    let v = d.string(forKey: Key.speechModel(p)) ?? ""
    return v.isEmpty ? p.defaultSpeechModel : v
  }
  func setSpeechModel(_ v: String, for p: ModelProvider) { set(v, Key.speechModel(p)) }
  func cleanupModel(_ p: ModelProvider) -> String {
    let v = d.string(forKey: Key.cleanupModel(p)) ?? ""
    return v.isEmpty ? p.defaultCleanupModel : v
  }
  func setCleanupModel(_ v: String, for p: ModelProvider) { set(v, Key.cleanupModel(p)) }

  // MARK: keys

  func apiKey(_ p: ModelProvider) -> String? { Keychain.read(account: p.rawValue) }
  @discardableResult
  func setAPIKey(_ key: String?, for p: ModelProvider) -> Bool {
    objectWillChange.send()
    return Keychain.write(key, account: p.rawValue)
  }
  func hasKey(_ p: ModelProvider) -> Bool { !(apiKey(p) ?? "").isEmpty }

  // MARK: cloud endpoints

  func speechEndpoint() -> CloudEndpoint {
    let p = speechProvider
    return CloudEndpoint(baseURL: baseURL(p), apiKey: apiKey(p), model: speechModel(p), requiresKey: p.needsKey, label: p.label)
  }
  func tidyEndpoint(_ p: ModelProvider) -> CloudEndpoint {
    CloudEndpoint(baseURL: baseURL(p), apiKey: apiKey(p), model: cleanupModel(p), requiresKey: p.needsKey, label: p.label)
  }

  /// What one dictation may send out. nil = nothing leaves the phone.
  func cloudPlan() -> CloudPlan? {
    if mode == .justsayitCloud {
      guard hasCloud, let text = licenceText else { return nil }
      return CloudPlan(dictate: CloudDictateEndpoint(licence: text))   // one request: recognition + tidy-up on our server
    }
    let speech: CloudEndpoint? = mode == .cloudAPI ? speechEndpoint() : nil
    var tidy: CloudEndpoint?
    if tidyStyle != .off, let p = tidyProvider { tidy = tidyEndpoint(p) }
    if speech == nil && tidy == nil { return nil }
    return CloudPlan(speech: speech, cleanup: tidy)
  }

  /// True when the chosen mode can run right now (a key for cloud).
  var cloudReady: Bool {
    if mode == .justsayitCloud { return hasCloud }
    let p = speechProvider
    return !p.needsKey || hasKey(p) || p == .compatible && !baseURL(p).isEmpty
  }
}

/// Generic-password Keychain items for this device only. Keys are readable after the first unlock so a dictation that
/// finishes while the phone is locked (a keyboard session in the background) can still sign its request.
enum Keychain {
  static let service = "com.kennylim.justsayit.ios.apikey"

  private static func base(_ account: String) -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
  }

  static func read(account: String) -> String? {
    var q = base(account)
    q[kSecReturnData as String] = true
    q[kSecMatchLimit as String] = kSecMatchLimitOne
    var out: AnyObject?
    guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
    return String(data: d, encoding: .utf8)
  }

  /// nil or empty removes the item. Updates in place, or adds, so a failed save never deletes the old key first.
  @discardableResult
  static func write(_ value: String?, account: String) -> Bool {
    let v = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if v.isEmpty {
      let s = SecItemDelete(base(account) as CFDictionary)
      return s == errSecSuccess || s == errSecItemNotFound
    }
    let attrs: [String: Any] = [kSecValueData as String: Data(v.utf8),
                                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
    var s = SecItemUpdate(base(account) as CFDictionary, attrs as CFDictionary)
    if s == errSecItemNotFound { s = SecItemAdd(base(account).merging(attrs) { a, _ in a } as CFDictionary, nil) }
    return s == errSecSuccess
  }
}
