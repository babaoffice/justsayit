import CryptoKit
import Foundation

// Offline-verifiable licences. A licence is `base64url(JSON payload) + "." + base64url(Ed25519 signature)`, signed over the
// exact payload bytes (what the first half decodes to), so nothing has to be re-serialised to check it. The Cloudflare
// Worker (beta/cf/src/license.js) signs; the app only holds the PUBLIC key (`LicenseKey.publicKeyBase64`).
// A licence is not a secret: it proves a purchase, it cannot be used to make another one.

/// What a licence says. Unknown fields and entitlements are ignored, so a newer licence still opens in an older app.
public struct LicensePayload: Codable, Equatable, Sendable {
  /// Format version. Only 1 exists.
  public var v: Int
  /// Licence id (derived from the checkout, same checkout = same id).
  public var id: String
  public var email: String?
  /// "byok" = your own key / your own server. "cloud" is reserved for the JustSayIt Cloud subscription.
  public var entitlements: [String]
  /// Unix seconds: when the first purchase was made.
  public var issued: Int
  /// Unix seconds: the end of the paid period plus `License.graceSeconds`. Past this the licence counts as locked.
  /// nil = never expires (a licence granted by hand).
  public var expires: Int?
  /// Stripe customer / subscription ids, so the app can renew the licence and open the billing portal.
  public var customer: String?
  public var subscription: String?
  /// The Stripe Checkout session this licence was first issued for.
  public var checkout: String?

  public init(v: Int = 1, id: String, email: String? = nil, entitlements: [String], issued: Int, expires: Int? = nil,
              customer: String? = nil, subscription: String? = nil, checkout: String? = nil) {
    self.v = v; self.id = id; self.email = email; self.entitlements = entitlements; self.issued = issued
    self.expires = expires; self.customer = customer; self.subscription = subscription; self.checkout = checkout
  }

  public func has(_ entitlement: String) -> Bool { entitlements.contains(entitlement) }

  public func isExpired(now: Date = Date()) -> Bool {
    guard let expires else { return false }
    return now.timeIntervalSince1970 >= Double(expires)
  }

  /// The entitlement counts only while the licence has not expired.
  public func grants(_ entitlement: String, now: Date = Date()) -> Bool { has(entitlement) && !isExpired(now: now) }

  /// The end of the paid period (what the user is told), without the grace days.
  public var paidUntil: Date? { expires.map { Date(timeIntervalSince1970: Double($0 - License.graceSeconds)) } }
}

public enum LicenseError: Error, Equatable, Sendable {
  /// Not `payload.signature`, not base64url, not JSON, or too long.
  case malformed
  /// The signature does not match the payload under this public key (tampered, or signed by another key).
  case badSignature
  /// Signed correctly but for a format version this app does not know.
  case unsupportedVersion
  /// Signed correctly, but its paid period (and grace days) is over. (Only returned where a licence is being added.)
  case expired

  /// A short sentence for the user.
  public var message: String {
    switch self {
    case .malformed: "That doesn't look like a JustSayIt licence."
    case .badSignature: "That licence isn't valid."
    case .unsupportedVersion: "That licence is from a newer version. Update JustSayIt and try again."
    case .expired: "That licence has expired. Renew it, then use the new licence."
    }
  }
}

public enum License {
  public static let maxLength = 4096
  /// Days of grace after the paid period ends (a late card, a short offline spell). Must match GRACE_DAYS in beta/cf/src/license.js.
  public static let graceSeconds = 14 * 86_400

  /// Checks `text` (whitespace and a `justsayit://license?key=` prefix are ignored) against the app's public key.
  public static func verify(_ text: String) -> Result<LicensePayload, LicenseError> {
    verify(text, publicKey: LicenseKey.publicKey)
  }

  public static func verify(_ text: String, publicKey: Curve25519.Signing.PublicKey) -> Result<LicensePayload, LicenseError> {
    let clean = normalise(text)
    guard !clean.isEmpty, clean.utf8.count <= maxLength else { return .failure(.malformed) }
    let parts = clean.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 2, let payloadBytes = base64URLDecode(String(parts[0])),
          let signature = base64URLDecode(String(parts[1])), signature.count == 64 else { return .failure(.malformed) }
    guard publicKey.isValidSignature(signature, for: payloadBytes) else { return .failure(.badSignature) }
    guard let payload = try? JSONDecoder().decode(LicensePayload.self, from: payloadBytes) else { return .failure(.malformed) }
    guard payload.v == 1 else { return .failure(.unsupportedVersion) }
    return .success(payload)
  }

  /// Trims all whitespace (a pasted licence often wraps) and accepts the whole `justsayit://license?key=…` link.
  public static func normalise(_ text: String) -> String {
    var t = String(text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) })
    if t.lowercased().hasPrefix("justsayit://"), let comps = URLComponents(string: t),
       let key = comps.queryItems?.first(where: { $0.name == "key" })?.value {
      t = key
    }
    return t
  }

  /// The licence in a `justsayit://license?key=…` link, nil for any other URL. The licence is NOT verified here.
  public static func key(fromURL url: URL) -> String? {
    guard url.scheme?.lowercased() == "justsayit", url.host?.lowercased() == "license",
          let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
          let key = comps.queryItems?.first(where: { $0.name == "key" })?.value, !key.isEmpty else { return nil }
    return key
  }

  // MARK: base64url (RFC 4648 §5, no padding)

  public static func base64URLDecode(_ s: String) -> Data? {
    var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    guard b.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "/") }) else { return nil }
    b += String(repeating: "=", count: (4 - b.count % 4) % 4)
    return Data(base64Encoded: b)
  }

  public static func base64URLEncode(_ d: Data) -> String {
    d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }
}
