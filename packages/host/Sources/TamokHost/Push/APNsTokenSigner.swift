#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
import Foundation

/// The provider token for APNs token auth: an ES256 JWT with header `{alg, kid}` and claims `{iss, iat}`.
///
/// Apple: refresh "no more than once every 20 minutes and no less than once every 60 minutes"; an `iat`
/// older than an hour gets 403 `ExpiredProviderToken`. The token is cached and re-signed after 50 minutes,
/// and a forced refresh (after a 403) is ignored while the token is younger than 20 minutes.
public actor APNsTokenSigner {
  public static let refreshAfter: TimeInterval = 50 * 60
  public static let minimumRefreshInterval: TimeInterval = 20 * 60

  private let credentials: APNsCredentials
  private let now: @Sendable () -> Date
  private var cached: (token: String, issuedAt: Date)?

  public init(credentials: APNsCredentials, now: @escaping @Sendable () -> Date = { Date() }) {
    self.credentials = credentials
    self.now = now
  }

  /// The current token, signed anew when there is none or it is 50 minutes old.
  public func token() throws -> String {
    let current = now()
    if let cached, current.timeIntervalSince(cached.issuedAt) < Self.refreshAfter,
       current >= cached.issuedAt
    {
      return cached.token
    }
    let token = try Self.makeJWT(credentials: credentials, issuedAt: current)
    cached = (token, current)
    return token
  }

  /// Drops the cached token after APNs rejected it, unless it is younger than 20 minutes.
  public func invalidate() {
    guard let cached, now().timeIntervalSince(cached.issuedAt) >= Self.minimumRefreshInterval else { return }
    self.cached = nil
  }

  /// `base64url(header).base64url(claims).base64url(signature)`, where the signature is CryptoKit's raw
  /// P-256 ECDSA signature over SHA-256 of the first two parts: 64 bytes, r || s (JWS ES256, RFC 7518
  /// §3.4), not DER.
  static func makeJWT(credentials: APNsCredentials, issuedAt: Date) throws -> String {
    let header = #"{"alg":"ES256","kid":"\#(alphanumerics(credentials.keyID))"}"#
    let claims = #"{"iss":"\#(alphanumerics(credentials.teamID))","iat":\#(Int(issuedAt.timeIntervalSince1970))}"#
    let signingInput = base64URL(Data(header.utf8)) + "." + base64URL(Data(claims.utf8))
    let signature = try credentials.privateKey.signature(for: Data(signingInput.utf8))
    return signingInput + "." + base64URL(signature.rawRepresentation)
  }

  static func base64URL(_ data: Data) -> String {
    data.base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  /// Key and Team IDs are 10 uppercase alphanumerics; anything else is dropped rather than escaped.
  private static func alphanumerics(_ text: String) -> String {
    String(text.unicodeScalars.filter { $0.isASCII && ($0.properties.isAlphabetic || ("0" ... "9").contains($0)) })
  }
}
