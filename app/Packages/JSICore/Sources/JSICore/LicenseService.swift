import CryptoKit
import Foundation

// Where the app talks to the licence Worker, and the pure rules for renewing a licence. The network call itself lives in
// the app target (LicenseRefresher.swift); the decisions are here so they can be tested.

public enum LicenseService {
  public static let baseURL = "https://justsayit-beta.justsayit.workers.dev"
  public static let buyURL = URL(string: baseURL + "/buy/byok")!
  /// JustSayIt Cloud: US$5 a month billed yearly (US$60), or US$8.99 monthly.
  public static func buyCloudURL(yearly: Bool) -> URL { URL(string: baseURL + "/buy/cloud?plan=" + (yearly ? "yearly" : "monthly"))! }
  public static let refreshURL = URL(string: baseURL + "/license/refresh")!

  /// The Stripe billing portal (cancel, card, invoices) for the customer in `licence`.
  public static func portalURL(licence: String, cancel: Bool = false) -> URL? {
    var c = URLComponents(string: baseURL + "/billing/portal")
    c?.queryItems = [URLQueryItem(name: "licence", value: License.normalise(licence))]
    if cancel { c?.queryItems?.append(URLQueryItem(name: "action", value: "cancel")) }
    return c?.url
  }

  /// Start asking for a fresh licence this long before `expires`.
  public static let refreshWindow: TimeInterval = 30 * 86_400
  /// At most one attempt per this long (the app checks at launch and then daily).
  public static let minRetryGap: TimeInterval = 20 * 3600

  /// A licence with a subscription is renewed quietly once it is within 30 days of its end (or already past it, so a
  /// renewal made after the grace period still gets picked up). A licence without `expires` or `subscription` never calls.
  public static func shouldRefresh(_ p: LicensePayload, lastAttempt: Date?, now: Date = Date()) -> Bool {
    guard let expires = p.expires, p.subscription != nil else { return false }
    guard Double(expires) - now.timeIntervalSince1970 < refreshWindow else { return false }
    if let lastAttempt, now.timeIntervalSince(lastAttempt) < minRetryGap { return false }
    return true
  }

  /// The Worker's answer to `POST /license/refresh` is `{"licence":"…"}`. Accept it only if it is validly signed, is the
  /// same licence (same id and subscription) and runs longer than the one we hold. Anything else: keep what we have.
  public static func acceptRefresh(responseBody: Data, current: LicensePayload,
                                  publicKey: Curve25519.Signing.PublicKey = LicenseKey.publicKey) -> (text: String, payload: LicensePayload)? {
    guard let obj = try? JSONSerialization.jsonObject(with: responseBody) as? [String: Any],
          let text = obj["licence"] as? String,
          case .success(let fresh) = License.verify(text, publicKey: publicKey),
          fresh.id == current.id, fresh.subscription == current.subscription,
          (fresh.expires ?? .max) > (current.expires ?? .max) else { return nil }
    return (License.normalise(text), fresh)
  }
}
