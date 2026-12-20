import Foundation
import Security

/// One paired machine (TAM-55): everything the app needs to reconnect to it and to tell it apart from the others.
///
/// - `id` is the app's own name for the pairing (a lowercase UUID), never shown and never sent to a host. Session
///   ids are namespaced with it (`HostSessionKey`), so two machines may report the same session id.
/// - The token is a secret: the whole record lives in the Keychain (`KeychainHostRecordStore`), never in
///   UserDefaults or a log.
/// - `pushKeyId` names this machine's push preview key. The key bytes themselves live in the Keychain group the
///   Notification Service Extension reads (`KeychainPushPreviewKeyStore`), looked up by that id.
public nonisolated struct HostRecord: Codable, Equatable, Hashable, Identifiable, Sendable {
  public var id: String
  public var endpoint: HostEndpoint
  public var deviceId: String
  public var token: String
  /// The name the host gave at pairing ("Alex's MacBook Pro").
  public var hostName: String
  /// The user's own name for the machine on this phone (Settings → Rename); nil keeps `hostName`.
  public var displayName: String?
  public var pushKeyId: String?
  public var pairedAt: Date
  /// This machine's registration at the push relay (TAM-147), when it pushes through the relay. Holds the owner key
  /// and the APNs token the relay knows, which is why it lives here in the Keychain with the rest of the record.
  public var pushRelay: PhoneRelayRegistration?

  public init(
    id: String,
    endpoint: HostEndpoint,
    deviceId: String,
    token: String,
    hostName: String,
    displayName: String? = nil,
    pushKeyId: String? = nil,
    pairedAt: Date,
    pushRelay: PhoneRelayRegistration? = nil
  ) {
    self.pushRelay = pushRelay
    self.id = id
    self.endpoint = endpoint
    self.deviceId = deviceId
    self.token = token
    self.hostName = hostName
    self.displayName = displayName
    self.pushKeyId = pushKeyId
    self.pairedAt = pairedAt
  }

  /// What the app calls the machine: the user's name, else the host's, else its address.
  public var name: String {
    if let displayName, !displayName.isEmpty {
      return displayName
    }
    return hostName.isEmpty ? endpoint.displayName : hostName
  }

  /// A fresh id for a new pairing.
  public static func newID() -> String {
    UUID().uuidString.lowercased()
  }

  /// Records in the order the app lists them: oldest pairing first, then by id.
  public static func ordered(_ records: [HostRecord]) -> [HostRecord] {
    records.sorted { lhs, rhs in
      lhs.pairedAt == rhs.pairedAt ? lhs.id < rhs.id : lhs.pairedAt < rhs.pairedAt
    }
  }

  /// A user rename: trimmed, at most 64 characters; empty (or the host's own name) goes back to the host's name.
  public static func cleanedDisplayName(_ name: String, hostName: String) -> String? {
    let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
    return trimmed.isEmpty || trimmed == hostName ? nil : trimmed
  }
}

public protocol HostRecordStoring {
  func loadAll() throws(CredentialStoreError) -> [HostRecord]
  func save(_ record: HostRecord) throws(CredentialStoreError)
  func delete(id: String) throws(CredentialStoreError)
}

/// Every paired machine as one generic password item in the iOS Keychain: service `com.hardmax.tamok.hosts`,
/// account = the record's id, value = the record as JSON.
///
/// Accessible after first unlock, this device only (like `KeychainCredentialStore`): survives reboots for
/// background reconnects, never syncs to iCloud Keychain or restores onto another phone. Items that do not
/// decode are skipped (and left alone) instead of failing the whole list.
public struct KeychainHostRecordStore: HostRecordStoring {
  public static let defaultService = "com.hardmax.tamok.hosts"
  public let service: String

  public init(service: String = KeychainHostRecordStore.defaultService) {
    self.service = service
  }

  private var baseQuery: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecUseDataProtectionKeychain as String: true,
    ]
  }

  public func loadAll() throws(CredentialStoreError) -> [HostRecord] {
    var query = baseQuery
    query[kSecReturnData as String] = true
    query[kSecReturnAttributes as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitAll
    var items: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &items)
    switch status {
    case errSecSuccess:
      let list = items as? [[String: Any]] ?? []
      let records = list.compactMap { item -> HostRecord? in
        guard let data = item[kSecValueData as String] as? Data,
              let record = try? JSONDecoder().decode(HostRecord.self, from: data),
              record.id == item[kSecAttrAccount as String] as? String
        else { return nil }
        return record
      }
      return HostRecord.ordered(records)
    case errSecItemNotFound:
      return []
    default:
      throw .keychain(status)
    }
  }

  public func save(_ record: HostRecord) throws(CredentialStoreError) {
    guard let data = try? JSONEncoder().encode(record) else {
      throw .corrupt
    }
    var query = baseQuery
    query[kSecAttrAccount as String] = record.id
    let attributes: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    ]
    let update = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    switch update {
    case errSecSuccess:
      return
    case errSecItemNotFound:
      let add = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
      guard add == errSecSuccess else {
        throw .keychain(add)
      }
    default:
      throw .keychain(update)
    }
  }

  public func delete(id: String) throws(CredentialStoreError) {
    var query = baseQuery
    query[kSecAttrAccount as String] = id
    let status = SecItemDelete(query as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw .keychain(status)
    }
  }
}

/// For tests and previews.
public final class InMemoryHostRecordStore: HostRecordStoring {
  public private(set) var records: [String: HostRecord]
  /// Tests: makes the next `save` fail, as a full or locked Keychain would.
  public var failsSaves = false

  public init(_ records: [HostRecord] = []) {
    self.records = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
  }

  public func loadAll() throws(CredentialStoreError) -> [HostRecord] {
    HostRecord.ordered(Array(records.values))
  }

  public func save(_ record: HostRecord) throws(CredentialStoreError) {
    if failsSaves {
      throw .keychain(errSecNotAvailable)
    }
    records[record.id] = record
  }

  public func delete(id: String) throws(CredentialStoreError) {
    records[id] = nil
  }
}
