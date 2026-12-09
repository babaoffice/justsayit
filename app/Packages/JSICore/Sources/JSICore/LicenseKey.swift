import CryptoKit
import Foundation

/// The public half of the licence signing key (base64 of the raw 32 bytes). Same text as `app/tools/license-public-key.txt`;
/// a test keeps the two equal. The private half lives only in ~/.config/justsayit/license_ed25519 and the Worker secret
/// LICENSE_SIGNING_KEY. It is not the Sparkle update key.
public enum LicenseKey {
  public static let publicKeyBase64 = "st+LV433Asr+SRvL/ptO+EzbZ2KYsjpkCwye4wPstZk="

  public static var publicKey: Curve25519.Signing.PublicKey {
    // A malformed constant is a programming error that the test suite catches.
    try! Curve25519.Signing.PublicKey(rawRepresentation: Data(base64Encoded: publicKeyBase64)!)
  }
}
