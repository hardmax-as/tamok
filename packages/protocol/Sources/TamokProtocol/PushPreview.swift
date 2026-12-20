#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
import Foundation

// MARK: - End-to-end encrypted push previews (TAM-30)

/// A paired device's push preview key: 32 random bytes made by the host at pairing (or on the first
/// `registerPushToken` of a device paired before TAM-30) and sent to that device only, over the
/// authenticated TLS connection (`PairResponse.pushKey`, `ServerFrame.pushKey`). The host seals each
/// alert's real title and body with it; the phone's Notification Service Extension opens them. Apple
/// sees only the envelope. A secret: never logged, on the host only in `devices.json` (mode 0600), on
/// the phone only in the Keychain.
public struct PushPreviewKey: Codable, Equatable, Hashable, Sendable {
  public static let byteCount = 32
  public static let idLength = 16

  /// 16 lowercase hex characters derived from the key (`derivedId`), so the phone can pick the right key
  /// when it is paired with more than one host. Reveals nothing about the key.
  public var id: String
  /// The 32 key bytes, base64.
  public var key: String

  public init(id: String, key: String) {
    self.id = id
    self.key = key
  }

  /// A key from raw bytes, with its derived id.
  public init(keyData: Data) {
    self.init(id: Self.derivedId(for: keyData), key: keyData.base64EncodedString())
  }

  /// A new key from the system's secure random generator.
  public static func generate() -> PushPreviewKey {
    PushPreviewKey(keyData: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
  }

  /// A fixed, PUBLIC key for `scripts/sim-push` and Debug builds in the Simulator only. Anyone can derive
  /// it, so nothing real is ever sealed with it: the host never hands it out, and only a Debug build
  /// installs it, when launched with `-TamokInstallSimulatorPushKey YES`.
  public static let simulatorTest = PushPreviewKey(
    keyData: Data(SHA256.hash(data: Data("tamok simulator push preview test key, never for real devices".utf8)))
  )

  /// First 16 hex characters of SHA-256 over a label and the key bytes.
  public static func derivedId(for keyData: Data) -> String {
    let digest = SHA256.hash(data: Data("tamok-push-preview-key-id:".utf8) + keyData)
    return String(digest.map { String(format: "%02x", $0) }.joined().prefix(idLength))
  }

  /// The key bytes, when the key is 32 bytes and its id matches them.
  public var keyData: Data? {
    guard key.utf8.count <= 64, let data = Data(base64Encoded: key), data.count == Self.byteCount,
          id == Self.derivedId(for: data) else { return nil }
    return data
  }

  public var isValid: Bool {
    keyData != nil
  }
}

/// What the phone shows instead of the generic alert. Capped on both sides.
public struct PushPreviewContent: Codable, Equatable, Sendable {
  public static let maxTitleCharacters = 100
  public static let maxBodyCharacters = 180
  /// Byte caps too, because one character can be many bytes (emoji sequences, stacked combining marks).
  public static let maxTitleBytes = 300
  public static let maxBodyBytes = 720

  public var title: String
  public var body: String

  public var action: PushActionBinding?

  public init(title: String, body: String, action: PushActionBinding? = nil) {
    self.title = title
    self.body = body
    self.action = action
  }

  /// The same content with control characters turned into spaces and title and body cut to their
  /// character and UTF-8 byte caps (the cut is marked with an ellipsis).
  public var capped: PushPreviewContent {
    PushPreviewContent(
      title: Self.cap(title, characters: Self.maxTitleCharacters, bytes: Self.maxTitleBytes),
      body: Self.cap(body, characters: Self.maxBodyCharacters, bytes: Self.maxBodyBytes),
      action: action
    )
  }

  static func cap(_ text: String, characters: Int, bytes: Int) -> String {
    let short = WireLimits.truncate(text, to: characters)
    let scalars = short.unicodeScalars.map { $0.properties.generalCategory == .control ? " " : $0 }
    let clean = WireLimits.truncate(String(String.UnicodeScalarView(scalars)), to: characters)
    guard clean.utf8.count > bytes else { return clean }
    var cut = Substring(clean)
    while !cut.isEmpty, cut.utf8.count + 3 > bytes {
      cut = cut.dropLast()
    }
    return cut + "…"
  }
}

/// `tamok.preview` in an APNs payload: `{"v": 1, "kid": "<key id>", "box": "<base64>"}`, where `box` is
/// ChaChaPoly's combined form (12-byte nonce, ciphertext, 16-byte tag) over the JSON of a
/// `PushPreviewContent`, with `"tamok-push-preview:v<v>:<kid>"` as authenticated data.
public struct PushPreviewEnvelope: Codable, Equatable, Sendable {
  public var version: Int
  public var keyId: String
  public var box: String

  public init(version: Int, keyId: String, box: String) {
    self.version = version
    self.keyId = keyId
    self.box = box
  }

  enum CodingKeys: String, CodingKey {
    case version = "v"
    case keyId = "kid"
    case box
  }
}

/// Seals and opens push previews. Both directions fail closed: nil, and the caller keeps (or sends) the
/// generic alert.
public enum PushPreviewCrypto {
  public static let version = 1
  /// Upper bound for `box` (base64 characters). Capped content always fits; anything longer is refused
  /// before decoding.
  public static let maxBoxCharacters = 3072

  /// Seals capped content with a fresh random nonce (tests pass a fixed one). Nil when the key is invalid
  /// or the result would exceed `maxBoxCharacters`.
  public static func seal(
    _ content: PushPreviewContent,
    with key: PushPreviewKey,
    nonce: ChaChaPoly.Nonce? = nil
  ) -> PushPreviewEnvelope? {
    guard let keyData = key.keyData else { return nil }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    guard let plaintext = try? encoder.encode(content.capped),
          let sealed = try? ChaChaPoly.seal(
            plaintext,
            using: SymmetricKey(data: keyData),
            nonce: nonce ?? ChaChaPoly.Nonce(),
            authenticating: authenticatedData(version: version, keyId: key.id)
          )
    else { return nil }
    let box = sealed.combined.base64EncodedString()
    guard box.utf8.count <= maxBoxCharacters else { return nil }
    return PushPreviewEnvelope(version: version, keyId: key.id, box: box)
  }

  /// Opens an envelope with `key`. Nil for an unknown version, another key id, an oversized or malformed
  /// box, a failed tag check, or content that is not a `PushPreviewContent`. The result is capped again.
  public static func open(_ envelope: PushPreviewEnvelope, with key: PushPreviewKey) -> PushPreviewContent? {
    guard envelope.version == version, envelope.keyId == key.id,
          envelope.box.utf8.count <= maxBoxCharacters,
          let keyData = key.keyData,
          let combined = Data(base64Encoded: envelope.box),
          let sealed = try? ChaChaPoly.SealedBox(combined: combined),
          let plaintext = try? ChaChaPoly.open(
            sealed,
            using: SymmetricKey(data: keyData),
            authenticating: authenticatedData(version: envelope.version, keyId: envelope.keyId)
          ),
          let content = try? JSONDecoder().decode(PushPreviewContent.self, from: plaintext)
    else { return nil }
    return content.capped
  }

  static func authenticatedData(version: Int, keyId: String) -> Data {
    Data("tamok-push-preview:v\(version):\(keyId)".utf8)
  }
}
