import CryptoKit
import Foundation
import JSICore

// What this copy of JustSayIt may do. Local mode is always free. "Your key" (a yearly subscription, US$1 a month billed
// yearly) unlocks Cloud API and Your server, for speech recognition and for tidy-up. Beta builds are unlocked outright.
//
// The licence is signed (JSICore `License`), so it sits in UserDefaults: it is proof of a purchase, not a secret.
// `hasBYOK` is read on every dictation (off the main thread), so it only reads UserDefaults and checks the signature.
// A locked app never fails a dictation: `ModelConfig.cloudPlan` returns nil and everything runs on this Mac.

final class Entitlements: ObservableObject, @unchecked Sendable {
  static let shared = Entitlements(defaults: .standard)

  enum Key {
    static let licence = "licenceKey"              // the licence text
    static let lastRefresh = "licenceLastRefresh"  // Date of the last quiet renewal attempt
  }

  /// Build-time flag (tools/build-app.sh: JSI_BETA_UNLOCK, default 1) written into Info.plist as JSIBetaUnlock.
  /// A bare `swift run` build has no Info.plist, so it counts as locked: the paywall can be tried without a bundle.
  static var buildBetaUnlock: Bool { (Bundle.main.object(forInfoDictionaryKey: "JSIBetaUnlock") as? Bool) ?? false }

  let betaUnlock: Bool
  private let defaults: UserDefaults
  private let publicKey: Curve25519.Signing.PublicKey
  private let clock: () -> Date
  private let lock = NSLock()
  private var cache: (text: String, payload: LicensePayload?)?

  init(defaults: UserDefaults, betaUnlock: Bool = Entitlements.buildBetaUnlock,
       publicKey: Curve25519.Signing.PublicKey = LicenseKey.publicKey, now: @escaping () -> Date = Date.init) {
    self.defaults = defaults
    self.betaUnlock = betaUnlock
    self.publicKey = publicKey
    self.clock = now
  }

  // MARK: what the licence says

  var licenceText: String? {
    let t = defaults.string(forKey: Key.licence)
    return (t?.isEmpty ?? true) ? nil : t
  }

  /// The saved licence when its signature is good, expired or not. nil = none saved (or it does not verify).
  var licence: LicensePayload? {
    guard let text = licenceText else { return nil }
    lock.lock(); defer { lock.unlock() }
    if let c = cache, c.text == text { return c.payload }
    let p = try? License.verify(text, publicKey: publicKey).get()
    cache = (text, p)
    return p
  }

  enum LicenceState: Equatable {
    case none
    case active(LicensePayload)
    case expired(LicensePayload)
  }

  var licenceState: LicenceState {
    guard let p = licence else { return .none }
    return p.isExpired(now: clock()) ? .expired(p) : .active(p)
  }

  /// A saved, unexpired licence includes "byok" (beta unlock not counted).
  var licenceGrantsBYOK: Bool { licence?.grants("byok", now: clock()) ?? false }

  // MARK: the gates

  /// Cloud API and Your server, for recognition and tidy-up.
  var hasBYOK: Bool { betaUnlock || licenceGrantsBYOK }
  /// JustSayIt Cloud (our server does recognition and tidy-up). Needs a saved, unexpired licence with the "cloud"
  /// entitlement. The beta unlock does NOT count: the server checks the licence on every request.
  var hasCloud: Bool { licence?.grants("cloud", now: clock()) ?? false }

  // MARK: changing the licence (call from the main thread)

  /// Saves `text` when it is a valid, unexpired licence of this app. Anything else leaves what is saved untouched.
  @discardableResult
  func setLicence(_ text: String) -> Result<LicensePayload, LicenseError> {
    switch License.verify(text, publicKey: publicKey) {
    case .failure(let e): return .failure(e)
    case .success(let p):
      guard !p.isExpired(now: clock()) else { return .failure(.expired) }
      store(License.normalise(text))
      return .success(p)
    }
  }

  /// A renewal from the Worker, already checked by `LicenseService.acceptRefresh`.
  func replaceLicence(with text: String) { store(text) }

  func removeLicence() {
    defaults.removeObject(forKey: Key.licence)
    notify()
  }

  var lastRefreshAttempt: Date? {
    get { defaults.object(forKey: Key.lastRefresh) as? Date }
    set { defaults.set(newValue, forKey: Key.lastRefresh) }
  }

  private func store(_ text: String) {
    defaults.set(text, forKey: Key.licence)
    notify()
  }

  private func notify() {
    DispatchQueue.main.async { [weak self] in self?.objectWillChange.send() }
  }
}
