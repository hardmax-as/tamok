import Foundation
import Security
import TamokClient

/// The public item attributes let one inaccessible password keep its place alongside readable machines.
struct SavedWorkspaceHost {
  let id: String
  let endpoint: HostEndpoint
  let record: HostRecord?
}

protocol WorkspaceRecordStoring {
  func load() throws -> [SavedWorkspaceHost]
  func save(_ record: HostRecord) throws
  func delete(id: String) throws
}

/// Generic passwords in the Mac's default file-based Keychain, scoped to this workspace service.
/// The development bundle has no provisioned access group for the data protection Keychain.
struct WorkspaceKeychain: WorkspaceRecordStoring {
  let disposablePath: String?

  init(disposablePath: String? = nil) {
    self.disposablePath = disposablePath
  }

  private let service = "com.hardmax.tamok.workspace.hosts"

  private func withKeychain<T>(_ body: (SecKeychain) throws -> T) throws -> T {
    // The legacy item ACL can prompt even with kSecUseAuthenticationUIFail. Serialize on MainActor
    // and fail closed if the process-wide interaction switch cannot be disabled.
    var previous: DarwinBoolean = true
    try check(SecKeychainGetUserInteractionAllowed(&previous))
    try check(SecKeychainSetUserInteractionAllowed(false))
    defer { SecKeychainSetUserInteractionAllowed(previous.boolValue) }
    var keychain: SecKeychain?
    if let disposablePath {
      try check(SecKeychainOpen(disposablePath, &keychain))
    } else {
      try check(SecKeychainCopyDefault(&keychain))
    }
    guard let keychain else { throw CredentialStoreError.corrupt }
    var status: SecKeychainStatus = 0
    try check(SecKeychainGetStatus(keychain, &status))
    guard status & UInt32(kSecUnlockStateStatus) != 0 else {
      throw CredentialStoreError.keychain(errSecInteractionNotAllowed)
    }
    return try body(keychain)
  }

  private func check(_ status: OSStatus) throws {
    guard status == errSecSuccess else { throw CredentialStoreError.keychain(status) }
  }

  private func query(_ keychain: SecKeychain, id: String? = nil) -> [String: Any] {
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecMatchSearchList as String: [keychain],
    ]
    query[kSecAttrAccount as String] = id
    return query
  }

  func load() throws -> [SavedWorkspaceHost] {
    try withKeychain { keychain in
      var list = query(keychain)
      list[kSecReturnAttributes as String] = true
      list[kSecMatchLimit as String] = kSecMatchLimitAll
      var result: CFTypeRef?
      let status = SecItemCopyMatching(list as CFDictionary, &result)
      if status == errSecItemNotFound {
        return []
      }
      try check(status)
      guard let items = result as? [[String: Any]] else { throw CredentialStoreError.corrupt }
      return items.compactMap { item in
        guard let id = item[kSecAttrAccount as String] as? String, UUID(uuidString: id) != nil,
              let address = item[kSecAttrLabel as String] as? String,
              let endpoint = try? HostEndpoint(userInput: address)
        else { return nil }
        var read = query(keychain, id: id)
        read[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &value)
        let record = (value as? Data).flatMap { try? JSONDecoder().decode(HostRecord.self, from: $0) }
        let valid = status == errSecSuccess && record?.id == id && record?.endpoint == endpoint &&
          record?.token.isEmpty == false && record?.deviceId.isEmpty == false
        return SavedWorkspaceHost(id: id, endpoint: endpoint, record: valid ? record : nil)
      }.sorted { $0.id < $1.id }
    }
  }

  func save(_ record: HostRecord) throws {
    try withKeychain { keychain in
      var match = query(keychain, id: record.id)
      let attributes: [String: Any] = try [
        kSecValueData as String: JSONEncoder().encode(record),
        kSecAttrLabel as String: record.endpoint.baseURL.absoluteString,
      ]
      let status = SecItemUpdate(match as CFDictionary, attributes as CFDictionary)
      if status == errSecItemNotFound {
        match.removeValue(forKey: kSecMatchSearchList as String)
        match[kSecUseKeychain as String] = keychain
        try check(SecItemAdd(match.merging(attributes) { _, new in new } as CFDictionary, nil))
      } else {
        try check(status)
      }
    }
  }

  func delete(id: String) throws {
    try withKeychain { keychain in
      let status = SecItemDelete(query(keychain, id: id) as CFDictionary)
      if status != errSecItemNotFound {
        try check(status)
      }
    }
  }
}
