import Foundation
import Security

/// What the app needs to reconnect to a paired host. The token is a secret: Keychain only, never logged.
public nonisolated struct HostCredentials: Codable, Equatable, Sendable {
  public var endpoint: HostEndpoint
  public var deviceId: String
  public var token: String
  public var hostName: String

  public init(endpoint: HostEndpoint, deviceId: String, token: String, hostName: String) {
    self.endpoint = endpoint
    self.deviceId = deviceId
    self.token = token
    self.hostName = hostName
  }
}

public nonisolated enum CredentialStoreError: Error, Equatable, Sendable {
  case keychain(OSStatus)
  case corrupt
}

public protocol CredentialStoring {
  func load() throws(CredentialStoreError) -> HostCredentials?
  func save(_ credentials: HostCredentials) throws(CredentialStoreError)
  func delete() throws(CredentialStoreError)
}

/// Stores one host's credentials as a generic password item in the iOS Keychain.
///
/// - Accessible after first unlock, this device only: survives reboots for background reconnects,
///   never syncs to iCloud Keychain or restores onto another phone.
/// - One item per `account`; phase 5 (multi-host) uses one account per host.
public struct KeychainCredentialStore: CredentialStoring {
  public let service: String
  public let account: String

  public init(service: String = "com.hardmax.tamok.host", account: String = "default") {
    self.service = service
    self.account = account
  }

  private var baseQuery: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecUseDataProtectionKeychain as String: true,
    ]
  }

  public func load() throws(CredentialStoreError) -> HostCredentials? {
    var query = baseQuery
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    switch status {
    case errSecSuccess:
      guard let data = item as? Data,
            let credentials = try? JSONDecoder().decode(HostCredentials.self, from: data)
      else {
        throw .corrupt
      }
      return credentials
    case errSecItemNotFound:
      return nil
    default:
      throw .keychain(status)
    }
  }

  public func save(_ credentials: HostCredentials) throws(CredentialStoreError) {
    guard let data = try? JSONEncoder().encode(credentials) else {
      throw .corrupt
    }
    let attributes: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    let update = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
    switch update {
    case errSecSuccess:
      return
    case errSecItemNotFound:
      let add = SecItemAdd(baseQuery.merging(attributes) { _, new in new } as CFDictionary, nil)
      guard add == errSecSuccess else {
        throw .keychain(add)
      }
    default:
      throw .keychain(update)
    }
  }

  public func delete() throws(CredentialStoreError) {
    let status = SecItemDelete(baseQuery as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw .keychain(status)
    }
  }
}

/// For tests and previews.
public final class InMemoryCredentialStore: CredentialStoring {
  public private(set) var stored: HostCredentials?

  public init(_ credentials: HostCredentials? = nil) {
    stored = credentials
  }

  public func load() throws(CredentialStoreError) -> HostCredentials? {
    stored
  }

  public func save(_ credentials: HostCredentials) throws(CredentialStoreError) {
    stored = credentials
  }

  public func delete() throws(CredentialStoreError) {
    stored = nil
  }
}
