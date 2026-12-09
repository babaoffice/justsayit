import Foundation
import JSICore
import JSIEngine

// Glue between the saved Models settings (`ModelConfig`) and the cloud engine (`CloudClient` in JSICore): which
// endpoints a dictation may use, and "Test connection" for the Models page.

/// What "Test connection" checks.
enum ConnectionKind { case speech, cleanup }

/// Which saved settings to test: a provider (its base URL, key and model) or the user's own server (speech only).
enum ConnectionTarget {
  case provider(ModelProvider)
  case server
}

extension ModelConfig {
  /// The model name sent to the user's own server: the "OpenAI compatible" provider's speech model when the user has
  /// set one (`setSpeechModel(_, for: .compatible)`), else `whisper-1`.
  var serverSpeechModel: String {
    let m = speechModel(.compatible).trimmingCharacters(in: .whitespacesAndNewlines)
    return m.isEmpty ? "whisper-1" : m
  }

  /// Speech endpoint for a provider (cloud API mode).
  func speechEndpoint(_ p: ModelProvider) -> CloudEndpoint {
    CloudEndpoint(baseURL: baseURL(p), apiKey: apiKey(p), model: speechModel(p), requiresKey: p.needsKey, label: p.label)
  }
  /// Speech endpoint for server mode. The key is optional.
  func serverEndpoint() -> CloudEndpoint {
    CloudEndpoint(baseURL: serverURL, apiKey: serverKey, model: serverSpeechModel, requiresKey: false, label: "your server")
  }
  /// Chat endpoint for cleanup by a provider.
  func cleanupEndpoint(_ p: ModelProvider) -> CloudEndpoint {
    CloudEndpoint(baseURL: baseURL(p), apiKey: apiKey(p), model: cleanupModel(p), requiresKey: p.needsKey, label: p.label)
  }

  /// What one dictation in `mode` may send out. nil = everything stays on this Mac (the default; no Keychain read).
  /// Raw mode has no cleanup, so its plan never has a cleanup endpoint.
  /// Cloud API and Your server need the paid unlock (`entitlements.hasBYOK`; beta builds are unlocked). Locked = nil here,
  /// so the dictation runs on this Mac like in the default mode: a dictation is never lost to the paywall.
  ///
  /// JustSayIt Cloud mode sends everything to our server in one request (recognition and tidy-up), so the user's own
  /// tidy-up setting does not apply. It needs a saved licence with "cloud" (a beta build is NOT enough: the server checks
  /// the licence); without one the dictation runs on this Mac.
  func cloudPlan(for mode: Mode) -> CloudPlan? {
    if self.mode == .justsayitCloud {
      guard entitlements.hasCloud, let licence = entitlements.licenceText else { return nil }
      return CloudPlan(dictate: CloudDictateEndpoint(baseURL: LicenseService.baseURL, licence: licence))
    }
    guard entitlements.hasBYOK else { return nil }
    var speech: CloudEndpoint?
    switch self.mode {
    case .local, .justsayitCloud: break   // (JustSayIt Cloud returned above)
    case .cloudAPI: speech = speechEndpoint(speechProvider)
    case .server: speech = serverEndpoint()
    }
    var cleanupEp: CloudEndpoint?
    if mode != .raw, case .provider(let p) = cleanup { cleanupEp = cleanupEndpoint(p) }
    if speech == nil && cleanupEp == nil { return nil }
    return CloudPlan(speech: speech, cleanup: cleanupEp)
  }

  /// `cloudPlan(for:)` run off the main thread: building the endpoints reads the Keychain the first time, and the main
  /// thread must never wait on that. Local recognition + local cleanup returns nil at once without a hop.
  func cloudPlanInBackground(for mode: Mode) async -> CloudPlan? {
    if self.mode == .justsayitCloud { return cloudPlan(for: mode) }   // no Keychain involved
    if self.mode == .local, cleanup == .local { return nil }
    if !entitlements.hasBYOK { return nil }   // locked: no Keychain read, no hop
    return await Task.detached(priority: .userInitiated) { [self] in cloudPlan(for: mode) }.value
  }

  /// "Test connection" of the Models page, using the saved settings. Speech sends one second of silence, cleanup sends
  /// "Say OK". On success: a short line with the time ("Speech works (412 ms)"); on failure a `CloudError` whose
  /// `localizedDescription` is a short sentence ("HTTP 401: Incorrect API key provided").
  /// Cleanup has no server target (the server is for speech only).
  func testConnection(_ kind: ConnectionKind, target: ConnectionTarget, client: CloudClient = CloudClient()) async -> Result<String, Error> {
    guard entitlements.hasBYOK else { return .failure(CloudError.network("Locked: unlock your own key first (Settings > Licence)")) }
    let endpoint: CloudEndpoint
    switch (kind, target) {
    case (.speech, .provider(let p)):
      guard p.supportsSpeech else { return .failure(CloudError.network("\(p.label) has no speech models here")) }
      endpoint = await Task.detached { [self] in speechEndpoint(p) }.value
    case (.speech, .server): endpoint = await Task.detached { [self] in serverEndpoint() }.value
    case (.cleanup, .provider(let p)): endpoint = await Task.detached { [self] in cleanupEndpoint(p) }.value
    case (.cleanup, .server): return .failure(CloudError.network("The server is used for speech only"))
    }
    return await testConnection(kind, endpoint: endpoint, client: client)
  }

  /// Same check for values that are typed but not saved yet.
  func testConnection(_ kind: ConnectionKind, endpoint: CloudEndpoint, client: CloudClient = CloudClient()) async -> Result<String, Error> {
    let r = kind == .speech ? await client.testSpeech(endpoint: endpoint) : await client.testCleanup(endpoint: endpoint)
    return r.mapError { $0 as Error }
  }
}
