#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
import Foundation

public enum PushEnvironment: String, Codable, Equatable, Hashable, Sendable {
  case sandbox
  case production
}

// MARK: - Push relay (TAM-147, docs/PUSH-RELAY.md)

// A host without Hardmax's APNs key can push through the Hardmax push relay. The phone registers its APNs
// token with the relay itself and gives the host only a handle and a send key, so the host never sees the
// token. These are the wire types between phone and host, and the request signature both of them use
// towards the relay. The relay's own code is not part of this repository; only its HTTP API is.

/// The relays Hardmax runs. The app registers only with one of these, whatever a host names.
public enum PushRelayOrigin {
  public static let production = "https://tamok-push.hardmax.no"
  public static let preview = "https://tamok-push-preview.hardmax.no"
  public static let known: Set<String> = [production, preview]

  /// An origin as the host and app compare it: `https://` + lowercase host, no path, no trailing slash.
  /// Nil for anything else (a path, a query, credentials, plain http).
  public static func normalized(_ text: String) -> String? {
    guard text.utf8.count <= 200, let components = URLComponents(string: text.trimmingCharacters(in: .whitespaces)),
          components.scheme?.lowercased() == "https", let host = components.host?.lowercased(), !host.isEmpty,
          components.user == nil, components.password == nil, components.query == nil, components.fragment == nil,
          components.path.isEmpty || components.path == "/"
    else { return nil }
    return "https://" + host + (components.port.map { ":\($0)" } ?? "")
  }
}

/// How a host sends this device's pushes, told to the device right after `hello` (before any session frame), so
/// the device knows whether to send its APNs token (`direct`) or a relay registration (`relay`). A host that
/// predates TAM-147 sends nothing: the device then sends its token as before.
public struct PushRoute: Codable, Equatable, Hashable, Sendable {
  public enum Mode: String, Codable, Equatable, Hashable, Sendable {
    /// The host holds the APNs key and sends to Apple itself; the device sends its APNs token.
    case direct
    /// The host pushes through the relay at `relay`; the device registers there and sends a handle.
    case relay
  }

  public var mode: Mode
  /// The relay origin (relay mode only).
  public var relay: String?
  /// The host already holds a relay registration from this device for `relay`. False asks the device to
  /// register (again), for example after the relay deleted it.
  public var registered: Bool

  public init(mode: Mode, relay: String? = nil, registered: Bool = false) {
    self.mode = mode
    self.relay = relay
    self.registered = registered
  }

  public static let direct = PushRoute(mode: .direct)
}

/// What the device gives a host in relay mode (`ClientFrame.registerPushRelay`): never the APNs token.
/// The send key is a secret: the host keeps it in `devices.json` (mode 0600) and never logs it.
public struct PushRelayRegistration: Codable, Equatable, Hashable, Sendable, CustomStringConvertible {
  /// The relay origin the registration lives on.
  public var relay: String
  public var handle: String
  public var sendKey: String
  public var environment: PushEnvironment

  public init(relay: String, handle: String, sendKey: String, environment: PushEnvironment) {
    self.relay = relay
    self.handle = handle
    self.sendKey = sendKey
    self.environment = environment
  }

  /// A handle is 16 random bytes in base64url (22 characters), a key 32 bytes (43 characters).
  public var isValid: Bool {
    PushRelayOrigin.normalized(relay) == relay && PushRelaySignature.isHandle(handle)
      && PushRelaySignature.keyData(sendKey) != nil
  }

  /// Never prints the send key.
  public var description: String {
    "PushRelayRegistration(relay: \(relay), handle: \(handle), environment: \(environment.rawValue))"
  }
}

/// The relay's request signature (docs/PUSH-RELAY.md, "Signatures"), pinned by
/// `Fixtures/push-relay-signature-vector.v1.json`.
public enum PushRelaySignature {
  public static let version = "tamok-relay-v1"
  public static let keyHeader = "tamok-relay-key"
  public static let timeHeader = "tamok-relay-time"
  public static let hostHeader = "tamok-relay-host"
  public static let signatureHeader = "tamok-relay-signature"

  public enum Scope: String, Sendable {
    /// The phone's key: refresh and unregister.
    case owner
    /// The host's key: push and unregister.
    case send
  }

  /// `tamok-relay-v1 LF METHOD LF path LF time LF host LF hex(SHA-256(body))`.
  public static func canonical(method: String, path: String, time: Int, host: String, body: Data) -> String {
    let digest = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
    return [version, method.uppercased(), path, String(time), host, digest].joined(separator: "\n")
  }

  /// base64url(HMAC-SHA256(key, canonical)).
  public static func sign(_ canonical: String, key: Data) -> String {
    let mac = HMAC<SHA256>.authenticationCode(for: Data(canonical.utf8), using: SymmetricKey(data: key))
    return base64URL(Data(mac))
  }

  /// What a signature covers.
  public struct Request: Equatable, Sendable {
    public var method: String
    public var path: String
    public var body: Data
    /// The host install id (`tamok-relay-host`), empty for the phone.
    public var host: String
    /// Unix seconds.
    public var time: Int

    public init(method: String, path: String, body: Data = Data(), host: String = "", time: Int) {
      self.method = method
      self.path = path
      self.body = body
      self.host = host
      self.time = time
    }

    public var canonical: String {
      PushRelaySignature.canonical(method: method, path: path, time: time, host: host, body: body)
    }
  }

  /// The headers for one signed request. Nil when `key` is not a 32-byte base64url key.
  public static func headers(for request: Request, key: String, scope: Scope) -> [String: String]? {
    guard let keyBytes = keyData(key) else { return nil }
    var headers = [
      keyHeader: scope.rawValue,
      timeHeader: String(request.time),
      signatureHeader: sign(request.canonical, key: keyBytes),
    ]
    if !request.host.isEmpty {
      headers[hostHeader] = request.host
    }
    return headers
  }

  /// The 32 bytes of a base64url key, or nil.
  public static func keyData(_ text: String) -> Data? {
    guard text.utf8.count == 43, let data = base64URLDecoded(text), data.count == 32 else { return nil }
    return data
  }

  public static func isHandle(_ text: String) -> Bool {
    text.utf8.count == 22 && text.utf8.allSatisfy(isBase64URL) && base64URLDecoded(text)?.count == 16
  }

  /// A random install id for `tamok-relay-host`: 16 bytes, base64url.
  public static func newHostID() -> String {
    base64URL(SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) })
  }

  public static func isHostID(_ text: String) -> Bool {
    (16 ... 64).contains(text.utf8.count) && text.utf8.allSatisfy(isBase64URL)
  }

  public static func base64URL(_ data: Data) -> String {
    data.base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  public static func base64URLDecoded(_ text: String) -> Data? {
    guard text.utf8.allSatisfy(isBase64URL), text.utf8.count % 4 != 1 else { return nil }
    var standard = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    standard += String(repeating: "=", count: (4 - standard.utf8.count % 4) % 4)
    return Data(base64Encoded: standard)
  }

  private static func isBase64URL(_ byte: UInt8) -> Bool {
    switch byte {
    case UInt8(ascii: "A") ... UInt8(ascii: "Z"), UInt8(ascii: "a") ... UInt8(ascii: "z"),
         UInt8(ascii: "0") ... UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"): true
    default: false
    }
  }
}

/// The relay's answer codes (`{"error": "<code>"}`), kept only when they look like one.
public enum PushRelayError {
  public static func code(in data: Data) -> String? {
    guard data.count <= 1024,
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let code = object["error"] as? String,
          (1 ... 40).contains(code.utf8.count),
          code.utf8.allSatisfy({ (97 ... 122).contains($0) || $0 == UInt8(ascii: "-") })
    else { return nil }
    return code
  }
}
