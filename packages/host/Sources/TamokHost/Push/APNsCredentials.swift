#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
import Foundation
import Synchronization
import TamokProtocol
#if canImport(Security)
  import Security
#endif

public enum APNsCredentialsError: Error, Equatable, Sendable, CustomStringConvertible {
  /// No Keychain item with this service and account.
  case notFound(service: String, account: String)
  /// The Keychain refused (locked, access denied, ...). Only the OSStatus is kept.
  case keychain(status: Int32)
  /// Reading the key needs the user's approval (a Keychain prompt), and this run may not show one.
  case needsApproval(service: String)
  /// The stored value is not a PEM-encoded P-256 private key. Nothing about the value is kept.
  case invalidKey

  public var description: String {
    switch self {
    case let .notFound(service, account):
      "No APNs key in the Keychain (service \(service), account \(account))"
    case let .keychain(status):
      "The Keychain refused to return the APNs key (OSStatus \(status))"
    case let .needsApproval(service):
      "The Keychain asks before tamok-host may read \(service); run `tamok-host push-test` in Terminal once "
        + "and choose Always Allow"
    case .invalidKey:
      "The APNs key in the Keychain is not a PEM P-256 private key (.p8)"
    }
  }
}

/// Reads a generic password. Behind a protocol so tests never touch the real Keychain.
public protocol KeychainReading: Sendable {
  func genericPassword(service: String, account: String) throws -> Data
}

/// The login Keychain through the Security framework. `SecItemCopyMatching` returns the stored bytes as
/// they are (the `security` CLI prints multi-line values hex-encoded; this does not,
/// docs/versions/2026-11-27-keychain-multiline.md).
///
/// `allowsPrompt: false` (the launchd `serve` run) never shows the Keychain's "allow access" dialog: a
/// binary that is not yet on the item's access list gets `errSecInteractionNotAllowed` at once instead of
/// a dialog nobody sees and a host that waits forever (TAM-35).
public struct SystemKeychain: KeychainReading {
  public let allowsPrompt: Bool

  public init(allowsPrompt: Bool = true) {
    self.allowsPrompt = allowsPrompt
  }

  public func genericPassword(service: String, account: String) throws -> Data {
    #if canImport(Security)
      var query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
        kSecReturnData as String: true,
        kSecMatchLimit as String: kSecMatchLimitOne,
      ]
      if !allowsPrompt {
        query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUIFail
      }
      var result: CFTypeRef?
      let status = try Self.withoutPrompts(!allowsPrompt) {
        SecItemCopyMatching(query as CFDictionary, &result)
      }
      switch status {
      case errSecSuccess:
        guard let data = result as? Data else { throw APNsCredentialsError.invalidKey }
        return data
      case errSecItemNotFound:
        throw APNsCredentialsError.notFound(service: service, account: account)
      case errSecInteractionNotAllowed, errSecAuthFailed:
        throw APNsCredentialsError.needsApproval(service: service)
      default:
        throw APNsCredentialsError.keychain(status: status)
      }
    #else
      throw APNsCredentialsError.notFound(service: service, account: account)
    #endif
  }
}

extension SystemKeychain {
  /// Whether a generic password exists, without reading it and without any prompt (TAM-147: Settings says whether
  /// this Mac can push without the relay). An item the Keychain will not show without approval still exists.
  /// Nil when the Keychain refuses for another reason.
  public static func contains(service: String, account: String) -> Bool? {
    #if canImport(Security)
      let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
        kSecReturnAttributes as String: true,
        kSecMatchLimit as String: kSecMatchLimitOne,
        kSecUseAuthenticationUI as String: kSecUseAuthenticationUIFail,
      ]
      var result: CFTypeRef?
      guard let status = try? withoutPrompts(true, { SecItemCopyMatching(query as CFDictionary, &result) }) else {
        return nil
      }
      switch status {
      case errSecSuccess, errSecInteractionNotAllowed, errSecAuthFailed: return true
      case errSecItemNotFound: return false
      default: return nil
      }
    #else
      return false
    #endif
  }

  /// `kSecUseAuthenticationUIFail` alone does not stop the legacy (file) Keychain's access-list dialog
  /// (macOS 27.2: the read still blocks on SecurityAgent), so interaction is also switched off for the
  /// process around the read. The API is deprecated but is the only switch for that dialog.
  private static let interactionLock = Mutex(())

  static func withoutPrompts<T>(_ enabled: Bool, _ body: () throws -> T) throws -> T {
    #if canImport(Security)
      try interactionLock.withLock { _ in
        guard enabled else { return try body() }
        var previous: DarwinBoolean = true
        let previousStatus = SecKeychainGetUserInteractionAllowed(&previous)
        guard previousStatus == errSecSuccess else {
          throw APNsCredentialsError.keychain(status: previousStatus)
        }
        let status = SecKeychainSetUserInteractionAllowed(false)
        guard status == errSecSuccess else { throw APNsCredentialsError.keychain(status: status) }
        defer { SecKeychainSetUserInteractionAllowed(previous.boolValue) }
        return try body()
      }
    #else
      _ = enabled
      return try body()
    #endif
  }
}

/// One APNs token-auth key: Key ID, Team ID and the P-256 private key from the .p8 file.
/// Its descriptions never include key material, so it is safe in string interpolation and dumps.
public struct APNsCredentials: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public let keyID: String
  public let teamID: String
  let privateKey: P256.Signing.PrivateKey

  public init(keyID: String, teamID: String, privateKey: P256.Signing.PrivateKey) {
    self.keyID = keyID
    self.teamID = teamID
    self.privateKey = privateKey
  }

  /// Loads the key for `environment` from the Keychain (service and account from `settings`).
  public static func load(
    _ environment: PushEnvironment,
    settings: APNsSettings,
    keychain: any KeychainReading = SystemKeychain()
  ) throws -> APNsCredentials {
    let reference = settings.key(for: environment)
    let data = try keychain.genericPassword(service: reference.keychainService, account: reference.keyID)
    return try APNsCredentials(keyID: reference.keyID, teamID: settings.teamID, privateKey: parsePEM(data))
  }

  /// Parses a .p8 (PKCS#8 `BEGIN PRIVATE KEY`) or SEC1 (`BEGIN EC PRIVATE KEY`) PEM. Also accepts the
  /// hex form the `security` CLI prints, in case a value was copied from there.
  public static func parsePEM(_ data: Data) throws -> P256.Signing.PrivateKey {
    guard data.count <= 16 * 1024,
          var text = String(bytes: data, encoding: .utf8) else { throw APNsCredentialsError.invalidKey }
    text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if !text.hasPrefix("-----BEGIN"),
       let decoded = hexDecoded(text),
       let pem = String(bytes: decoded, encoding: .utf8)
    {
      text = pem.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    do {
      return try P256.Signing.PrivateKey(pemRepresentation: text)
    } catch {
      // CryptoKit's error could describe the input; replace it.
      throw APNsCredentialsError.invalidKey
    }
  }

  static func hexDecoded(_ text: String) -> Data? {
    let digits = Array(text.utf8)
    guard !digits.isEmpty, digits.count.isMultiple(of: 2) else { return nil }
    var bytes = [UInt8]()
    bytes.reserveCapacity(digits.count / 2)
    var index = 0
    while index < digits.count {
      guard let high = hexValue(digits[index]), let low = hexValue(digits[index + 1]) else { return nil }
      bytes.append(high << 4 | low)
      index += 2
    }
    return Data(bytes)
  }

  private static func hexValue(_ character: UInt8) -> UInt8? {
    switch character {
    case UInt8(ascii: "0") ... UInt8(ascii: "9"): character - UInt8(ascii: "0")
    case UInt8(ascii: "a") ... UInt8(ascii: "f"): character - UInt8(ascii: "a") + 10
    case UInt8(ascii: "A") ... UInt8(ascii: "F"): character - UInt8(ascii: "A") + 10
    default: nil
    }
  }

  public var description: String {
    "APNsCredentials(keyID: \(keyID), teamID: \(teamID))"
  }

  public var debugDescription: String {
    description
  }

  public var customMirror: Mirror {
    Mirror(self, children: ["keyID": keyID, "teamID": teamID], displayStyle: .struct)
  }
}
