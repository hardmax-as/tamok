#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
import Foundation

// MARK: - Push

/// What a push may carry to identify a session. Session ids can contain names the user chose
/// (a zmx session named after a repo), so pushes carry only this opaque reference; the app matches it
/// against `pushReference(for:)` of the sessions it knows.
public enum PushReference {
  /// The first 32 hex characters of SHA-256 over the session id.
  public static func forSession(_ sessionID: String) -> String {
    let digest = SHA256.hash(data: Data(sessionID.utf8))
    return String(digest.map { String(format: "%02x", $0) }.joined().prefix(length))
  }

  /// The same session on two paired Macs must have distinct Focus criteria on the phone.
  public static func focus(pairingKeyID: String, sessionReference: String) -> String {
    forSession("tamok-focus-v1/" + pairingKeyID + "/" + sessionReference)
  }

  public static let length = 32

  /// Whether `text` has the shape of a reference (32 lowercase hex characters). Anything else in a push
  /// payload is ignored.
  public static func isValid(_ text: String) -> Bool {
    text.utf8.count == length && text.utf8.allSatisfy { (48 ... 57).contains($0) || (97 ... 102).contains($0) }
  }
}
