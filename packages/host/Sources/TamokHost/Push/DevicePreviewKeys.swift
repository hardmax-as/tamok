#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import Synchronization
#if canImport(Security)
  import Security
#endif

/// One immutable generic password per device. An interrupted insert can be retried without
/// overwriting the bytes a previously paired phone still holds.
public protocol DevicePreviewKeys: Sendable {
  func read(device: String) throws -> Data?
  func insertIfAbsent(_ bytes: Data, device: String) throws
  func remove(device: String) throws
}

struct KeychainPreviewKeys: DevicePreviewKeys {
  let disposablePath: String?
  let environment: [String: String]?

  init(disposablePath: String? = nil, environment: [String: String]? = nil) {
    self.disposablePath = disposablePath
    self.environment = environment
  }

  #if canImport(Security)
    /// Pin all three operations to the same file Keychain. Refuse a locked Keychain before
    /// interpreting item-not-found, including on delete. The login Keychain's legacy ACL
    /// also needs the process-wide TAM-35 interaction switch.
    private func access<T>(device: String, _ body: ([String: Any], SecKeychain) throws -> T) throws -> T {
      try SystemKeychain.withoutPrompts(true) {
        var file: SecKeychain?
        let status = if let disposablePath {
          SecKeychainOpen(disposablePath, &file)
        } else {
          SecKeychainCopyDefault(&file)
        }
        guard status == errSecSuccess, let file else { throw DeviceStoreError.previewKeyUnavailable }
        var state: SecKeychainStatus = 0
        guard SecKeychainGetStatus(file, &state) == errSecSuccess, state & UInt32(kSecUnlockStateStatus) != 0 else {
          throw DeviceStoreError.previewKeyUnavailable
        }
        return try body([
          kSecClass as String: kSecClassGenericPassword,
          kSecAttrService as String: "com.hardmax.tamok.host.push-preview",
          kSecAttrAccount as String: device,
        ], file)
      }
    }

    func read(device: String) throws -> Data? {
      try access(device: device) { match, file in
        var query = match
        query[kSecMatchSearchList as String] = [file]
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
          return nil
        }
        guard status == errSecSuccess, let bytes = result as? Data else { throw DeviceStoreError.previewKeyUnavailable }
        return bytes
      }
    }

    func insertIfAbsent(_ bytes: Data, device: String) throws {
      try access(device: device) { match, file in
        var item = match
        item[kSecUseKeychain as String] = file
        item[kSecValueData as String] = bytes
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecDuplicateItem
        else { throw DeviceStoreError.previewKeyUnavailable }
      }
    }

    func remove(device: String) throws {
      try access(device: device) { match, file in
        var query = match
        query[kSecMatchSearchList as String] = [file]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound
        else { throw DeviceStoreError.previewKeyUnavailable }
      }
    }
  #else
    private static let fileLock = Mutex(())
    private static let maxFileBytes = 1024 * 1024

    func resolvedFileURL() throws -> URL {
      if let disposablePath {
        return URL(fileURLWithPath: disposablePath)
      }
      let env = environment ?? ProcessInfo.processInfo.environment
      do {
        return try HostConfig.defaultDataDirectory(environment: env).appending(path: "preview-keys.json")
      } catch {
        throw DeviceStoreError.previewKeyUnavailable
      }
    }

    private func loadAll() throws -> [String: Data] {
      let url = try resolvedFileURL()
      let fd = PlatformC.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
      if fd < 0 {
        if errno == ENOENT {
          return [:]
        }
        throw DeviceStoreError.previewKeyUnavailable
      }
      defer { PlatformC.close(fd) }
      var info = stat()
      guard PlatformC.fstat(fd, &info) == 0,
            info.st_mode & S_IFMT == S_IFREG,
            info.st_uid == geteuid(),
            info.st_mode & 0o077 == 0,
            info.st_size >= 0,
            info.st_size <= Self.maxFileBytes
      else { throw DeviceStoreError.previewKeyUnavailable }
      var data = Data()
      var chunk = [UInt8](repeating: 0, count: 4096)
      while data.count <= Self.maxFileBytes {
        let count = PlatformC.read(fd, &chunk, chunk.count)
        if count == 0 {
          break
        }
        if count < 0 {
          if errno == EINTR {
            continue
          }
          throw DeviceStoreError.previewKeyUnavailable
        }
        data.append(contentsOf: chunk[0 ..< count])
      }
      guard data.count <= Self.maxFileBytes,
            let decoded = try? JSONDecoder().decode([String: Data].self, from: data)
      else { throw DeviceStoreError.previewKeyUnavailable }
      return decoded
    }

    private func saveAll(_ items: [String: Data]) throws {
      let url = try resolvedFileURL()
      let directory = url.deletingLastPathComponent()
      do {
        try SecureFile.ensureDirectory(directory)
        var dirInfo = stat()
        guard lstat(directory.path, &dirInfo) == 0,
              dirInfo.st_mode & S_IFMT == S_IFDIR,
              dirInfo.st_uid == geteuid(),
              dirInfo.st_mode & 0o077 == 0
        else { throw DeviceStoreError.previewKeyUnavailable }
        let encoded = try JSONEncoder().encode(items)
        try SecureFile.write(encoded, to: url)
      } catch let error as DeviceStoreError {
        throw error
      } catch {
        throw DeviceStoreError.previewKeyUnavailable
      }
    }

    func read(device: String) throws -> Data? {
      try Self.fileLock.withLock { _ in try loadAll()[device] }
    }

    func insertIfAbsent(_ bytes: Data, device: String) throws {
      try Self.fileLock.withLock { _ in
        var items = try loadAll()
        guard items[device] == nil else { return }
        items[device] = bytes
        try saveAll(items)
      }
    }

    func remove(device: String) throws {
      try Self.fileLock.withLock { _ in
        var items = try loadAll()
        guard items.removeValue(forKey: device) != nil else { return }
        try saveAll(items)
      }
    }
  #endif
}

/// Process-local storage for disposable fixture hosts. Tests can share an instance across stores.
public final class FixturePreviewKeys: DevicePreviewKeys {
  private let items = Mutex([String: Data]())
  public init() {}
  public func read(device: String) -> Data? {
    items.withLock { $0[device] }
  }

  public func insertIfAbsent(_ bytes: Data, device: String) {
    items.withLock { $0[device] = $0[device] ?? bytes }
  }

  public func remove(device: String) {
    items.withLock { _ = $0.removeValue(forKey: device) }
  }
}
