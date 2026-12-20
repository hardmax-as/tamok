import Foundation
import Security
import Synchronization
import TamokProtocol

public nonisolated enum PushPreviewKeyStoreError: Error, Equatable, Sendable {
  case invalidKey
  case keychain(OSStatus)
}

/// Where the phone keeps its push preview keys (TAM-30), one per paired host, looked up by key id.
/// The app writes them; the Notification Service Extension only reads them.
public nonisolated protocol PushPreviewKeyStoring: Sendable {
  func save(_ key: PushPreviewKey) throws(PushPreviewKeyStoreError)
  func key(id: String) -> PushPreviewKey?
  /// The ids of every stored key (one per paired machine, TAM-55).
  func keyIDs() -> [String]
  /// Forgets one machine's key (Settings → Remove).
  func delete(id: String) throws(PushPreviewKeyStoreError)
  func deleteAll() throws(PushPreviewKeyStoreError)
}

/// Push preview keys as generic password items in a Keychain access group that the app and its
/// Notification Service Extension share (`keychain-access-groups`, apps/ios/Config/*.entitlements).
///
/// - Accessible after first unlock, this device only: the extension must decrypt while the phone is
///   locked, and the key must never sync to iCloud Keychain or restore onto another phone.
/// - Account = key id, value = the 32 key bytes. A read checks that the bytes still derive that id.
public nonisolated struct KeychainPushPreviewKeyStore: PushPreviewKeyStoring {
  public static let service = "com.hardmax.tamok.push-preview"
  /// The Info.plist key that holds the shared access group, `$(AppIdentifierPrefix)com.hardmax.tamok.push`
  /// expanded at build time (the team prefix is not known to the code otherwise).
  public static let accessGroupInfoKey = "TamokPushKeyAccessGroup"

  public let accessGroup: String?

  public init(accessGroup: String?) {
    self.accessGroup = accessGroup
  }

  /// The store for the shared access group named in the running bundle's Info.plist, or nil when the
  /// bundle does not name one (for example a unit-test bundle without the entitlement).
  public static func fromBundle(_ bundle: Bundle = .main) -> KeychainPushPreviewKeyStore? {
    guard let group = bundle.object(forInfoDictionaryKey: accessGroupInfoKey) as? String,
          !group.isEmpty, !group.contains("$(") else { return nil }
    return KeychainPushPreviewKeyStore(accessGroup: group)
  }

  private var baseQuery: [String: Any] {
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Self.service,
      kSecUseDataProtectionKeychain as String: true,
    ]
    if let accessGroup {
      query[kSecAttrAccessGroup as String] = accessGroup
    }
    return query
  }

  public func save(_ key: PushPreviewKey) throws(PushPreviewKeyStoreError) {
    guard let bytes = key.keyData else {
      throw .invalidKey
    }
    var query = baseQuery
    query[kSecAttrAccount as String] = key.id
    let attributes: [String: Any] = [
      kSecValueData as String: bytes,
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

  public func key(id: String) -> PushPreviewKey? {
    guard Self.isKeyID(id) else {
      return nil
    }
    var query = baseQuery
    query[kSecAttrAccount as String] = id
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data,
          data.count == PushPreviewKey.byteCount
    else {
      return nil
    }
    let key = PushPreviewKey(keyData: data)
    return key.id == id ? key : nil
  }

  public func keyIDs() -> [String] {
    var query = baseQuery
    query[kSecReturnAttributes as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitAll
    var items: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &items) == errSecSuccess else {
      return []
    }
    let list = items as? [[String: Any]] ?? []
    return list.compactMap { $0[kSecAttrAccount as String] as? String }.filter(Self.isKeyID).sorted()
  }

  public func delete(id: String) throws(PushPreviewKeyStoreError) {
    var query = baseQuery
    query[kSecAttrAccount as String] = id
    let status = SecItemDelete(query as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw .keychain(status)
    }
  }

  public func deleteAll() throws(PushPreviewKeyStoreError) {
    let status = SecItemDelete(baseQuery as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw .keychain(status)
    }
  }

  /// 16 lowercase hex characters (`PushPreviewKey.derivedId`).
  static func isKeyID(_ id: String) -> Bool {
    id.utf8.count == PushPreviewKey.idLength
      && id.utf8.allSatisfy { (48 ... 57).contains($0) || (97 ... 102).contains($0) }
  }
}

/// For tests and previews.
public final nonisolated class InMemoryPushPreviewKeyStore: PushPreviewKeyStoring {
  private let keys = Mutex<[String: PushPreviewKey]>([:])

  public init() {}

  public func save(_ key: PushPreviewKey) throws(PushPreviewKeyStoreError) {
    guard key.isValid else {
      throw .invalidKey
    }
    keys.withLock { $0[key.id] = key }
  }

  public func key(id: String) -> PushPreviewKey? {
    keys.withLock { $0[id] }
  }

  public func keyIDs() -> [String] {
    keys.withLock { $0.keys.sorted() }
  }

  public func delete(id: String) throws(PushPreviewKeyStoreError) {
    _ = keys.withLock { $0.removeValue(forKey: id) }
  }

  public func deleteAll() throws(PushPreviewKeyStoreError) {
    keys.withLock { $0.removeAll() }
  }
}
