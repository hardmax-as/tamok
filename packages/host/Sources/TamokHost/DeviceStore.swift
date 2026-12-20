#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
import Foundation
import TamokProtocol

/// A paired device as stored on disk. The token itself is never stored, only its SHA-256.
public struct DeviceRecord: Codable, Equatable, Sendable {
  public var id: String
  public var name: String
  public var tokenSHA256: String
  public var pairedAt: Date
  var activity: StoredActivityToken?
  public var pushToken: String?
  public var pushEnvironment: PushEnvironment?
  public var pushPreviewKeyId: String?
  /// Relay mode (TAM-147): the device's registration at the push relay, instead of its APNs token, which this host
  /// then never sees. The send key in it is a secret: only in this file (mode 0600), never printed or logged. It can
  /// only make the relay send its fixed generic alerts to this one phone, rate-limited.
  public var pushRelay: PushRelayRegistration?
  /// Only legacy records contain this field. Keep it until the exact bytes are verified in the Keychain.
  fileprivate var pushPreviewKey: PushPreviewKey?

  var pairingKeyID: String? {
    pushPreviewKeyId ?? (pushPreviewKey?.isValid == true ? pushPreviewKey?.id : nil)
  }
}

public enum DeviceStoreError: Error, Equatable, Sendable {
  case invalidCode
  case tooManyAttempts
  case previewKeyUnavailable
  case invalidPushToken
}

/// What `DeviceStore.pair` hands back, once, for the pairing reply.
public struct PairedDevice: Equatable, Sendable {
  public var deviceId: String
  public var token: String
  public var pushKey: PushPreviewKey?
}

/// Pairing codes and device tokens, persisted in the data directory with mode 0600.
/// The files are re-read on every call, because `tamok-host pair` and `tamok-host devices` run as
/// separate processes while `serve` is running.
public actor DeviceStore {
  public static let codeLength = 8
  public static let codeLifetime: TimeInterval = 10 * 60
  /// No 0/O, 1/I/L: codes are typed by hand.
  static let codeAlphabet = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")
  static let maxFailedAttemptsPerMinute = 10

  #if canImport(Darwin)
    /// This actor's executor (`DeviceStore+Executor.swift`): its lock waits, Keychain and file I/O stay off the pool.
    let queue = DispatchSerialQueue(label: "tamok.devices", qos: .userInitiated)
  #endif

  private let devicesURL: URL
  private let codesURL: URL
  private let previewKeys: any DevicePreviewKeys
  private let writeDevices: @Sendable (Data, URL) throws -> Void
  private let now: @Sendable () -> Date
  private var failedAttempts: [Date] = []
  /// `serve --fixtures` only (`FixtureControl`): a code that pairs more than once, never stored on disk.
  private let fixturePairingCode: String?

  struct DevicesFile: Codable {
    var devices: [DeviceRecord] = []
    var pendingKeyDeletes: [String]?
  }

  private struct CodeRecord: Codable {
    var codeSHA256: String
    var expiresAt: Date
  }

  private struct CodesFile: Codable {
    var codes: [CodeRecord] = []
  }

  public init(
    directory: URL,
    fixturePairingCode: String? = nil,
    previewKeys: (any DevicePreviewKeys)? = nil,
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.init(
      directory: directory,
      fixturePairingCode: fixturePairingCode,
      previewKeys: previewKeys ?? (fixturePairingCode == nil ? KeychainPreviewKeys() : FixturePreviewKeys()),
      now: now,
      writeDevices: SecureFile.write
    )
  }

  init(
    directory: URL,
    fixturePairingCode: String? = nil,
    previewKeys: any DevicePreviewKeys,
    now: @escaping @Sendable () -> Date = { Date() },
    writeDevices: @escaping @Sendable (Data, URL) throws -> Void
  ) {
    self.previewKeys = previewKeys
    self.writeDevices = writeDevices
    devicesURL = directory.appendingPathComponent(fixturePairingCode == nil ? "devices.json" : "fixture-devices.json")
    codesURL = directory.appendingPathComponent("pairing-codes.json")
    self.fixturePairingCode = fixturePairingCode.map(Self.normalize)
    self.now = now
  }

  // MARK: Pairing codes

  /// Creates a one-time code valid for 10 minutes. Only its hash is written to disk.
  public func createPairingCode() throws -> (code: String, expiresAt: Date) {
    try withStoreLock {
      var generator = SystemRandomNumberGenerator()
      let code = String((0 ..< Self.codeLength).map { _ in Self.codeAlphabet.randomElement(using: &generator) ?? "A" })
      let expiresAt = now().addingTimeInterval(Self.codeLifetime)
      var file = loadCodes()
      file.codes.append(CodeRecord(codeSHA256: Self.sha256(Self.normalize(code)), expiresAt: expiresAt))
      try save(file)
      return (code, expiresAt)
    }
  }

  /// Consumes a pairing code and creates a device with a fresh 32-byte token and push preview key.
  /// Returns the device id, the token and the key (sent once, to the device only).
  public func pair(code: String, deviceName: String) throws -> PairedDevice {
    try withStoreLock {
      let current = now()
      failedAttempts.removeAll { current.timeIntervalSince($0) > 60 }
      guard failedAttempts.count < Self.maxFailedAttemptsPerMinute else { throw DeviceStoreError.tooManyAttempts }
      var codes = loadCodes()
      let hash = Self.sha256(Self.normalize(code))
      if let fixture = fixturePairingCode, Self.constantTimeEqual(Self.sha256(fixture), hash) {
        // Fixture mode: reusable, nothing to consume.
      } else if let index = codes.codes.firstIndex(where: { Self.constantTimeEqual($0.codeSHA256, hash) }) {
        codes.codes.remove(at: index)
        try save(codes)
      } else {
        failedAttempts.append(current)
        throw DeviceStoreError.invalidCode
      }

      var tokenBytes = [UInt8](repeating: 0, count: 32)
      var generator = SystemRandomNumberGenerator()
      for i in tokenBytes.indices {
        tokenBytes[i] = generator.next()
      }
      let token = Data(tokenBytes).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
      let name = String(deviceName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
      let record = DeviceRecord(
        id: "dev-" + UUID().uuidString.lowercased(),
        name: name.isEmpty ? "Device" : name,
        tokenSHA256: Self.sha256(token),
        pairedAt: current
      )
      var devices = try loadDevices()
      devices.devices.append(record)
      try save(devices)
      // The account now has a durable owner, even if the process stops after inserting the key.
      // A refused Keychain still permits pairing and generic push. Registration retries provisioning.
      let key = try? resolveKey(in: &devices, at: devices.devices.count - 1, create: true)
      return PairedDevice(deviceId: record.id, token: token, pushKey: key)
    }
  }

  // MARK: Devices

  /// The device a bearer token belongs to, or nil.
  public func authenticate(token: String) -> DeviceRecord? {
    guard !token.isEmpty, token.count <= 256 else { return nil }
    let hash = Self.sha256(token)
    return (try? loadDevices())?.devices.first { Self.constantTimeEqual($0.tokenSHA256, hash) }
  }

  /// Reads current pairing membership, including changes made through another store instance.
  public func contains(id: String) -> Bool {
    (try? loadDevices())?.devices.contains { $0.id == id } ?? false
  }

  public func list() -> [DeviceRecord] {
    (try? loadDevices())?.devices ?? []
  }

  /// Removes a device from the membership used by new and open connections. Returns false if unknown.
  @discardableResult
  public func revoke(id: String) throws -> Bool {
    try withStoreLock {
      var devices = try loadDevices()
      if devices.devices.contains(where: { $0.id == id }) {
        devices.devices.removeAll { $0.id == id }
        devices.pendingKeyDeletes = (devices.pendingKeyDeletes ?? []) + [id]
        try save(devices)
      } else if devices.pendingKeyDeletes?.contains(id) != true {
        return false
      }
      try finishRevocation(id, in: &devices)
      return true
    }
  }

  /// Stores the APNs token and environment a device registered. The token must be hex and at most
  /// `PushTokens.maxLength` characters. A token belongs to one device, so it is cleared from any other
  /// record (the same phone paired again). Revoking the device removes its token with the record.
  public func setPushToken(_ token: String, environment: PushEnvironment, deviceId: String) throws {
    try withStoreLock {
      guard let token = PushTokens.normalized(token) else { throw DeviceStoreError.invalidPushToken }
      var devices = try loadDevices()
      guard let index = devices.devices.firstIndex(where: { $0.id == deviceId }) else { return }
      let before = devices
      for other in devices.devices.indices where other != index && devices.devices[other].pushToken == token {
        devices.devices[other].pushToken = nil
        devices.devices[other].pushEnvironment = nil
      }
      devices.devices[index].pushToken = token
      devices.devices[index].pushEnvironment = environment
      // One route per device: a direct token replaces a relay registration (the phone deletes it at the relay).
      devices.devices[index].pushRelay = nil
      guard devices.devices != before.devices else { return }
      try save(devices)
    }
  }

  /// Fetch keys only for recipients whose payload can carry a preview.
  public func pushTargets(includePreview: Bool = true, deviceId: String? = nil) -> [PushTarget] {
    (try? withStoreLock {
      var file = try loadDevices()
      return file.devices.indices.compactMap { index in
        let device = file.devices[index]
        guard deviceId == nil || deviceId == device.id,
              let token = device.pushToken, let environment = device.pushEnvironment else { return nil }
        let key = includePreview ? try? resolveKey(in: &file, at: index, create: false) : nil
        return PushTarget(
          deviceId: device.id,
          token: token,
          environment: environment,
          previewKey: key,
          pairingKeyID: file.devices[index].pairingKeyID
        )
      }
    }) ?? []
  }

  public func pushPreviewKey(deviceId: String) throws -> PushPreviewKey? {
    try withStoreLock {
      var file = try loadDevices()
      guard let index = file.devices.firstIndex(where: { $0.id == deviceId }) else { return nil }
      return try resolveKey(in: &file, at: index, create: true)
    }
  }

  /// Startup retries migrations and interrupted key deletions independently for each device.
  func recoverPreviewKeys() throws {
    try withStoreLock {
      var file = try loadDevices()
      for index in file.devices.indices where file.devices[index].pushPreviewKey != nil {
        _ = try? resolveKey(in: &file, at: index, create: false)
      }
      for id in file.pendingKeyDeletes ?? [] {
        try? finishRevocation(id, in: &file)
      }
    }
  }

  private func finishRevocation(_ id: String, in file: inout DevicesFile) throws {
    try previewKeys.remove(device: id)
    var updated = file
    updated.pendingKeyDeletes?.removeAll { $0 == id }
    if updated.pendingKeyDeletes?.isEmpty == true {
      updated.pendingKeyDeletes = nil
    }
    try save(updated)
    file = updated
  }

  /// Called under the file lock. Never replace an existing item or mint a replacement for a
  /// committed key ID. A pre-TAM-30 device obtains its first key at registration.
  func resolveKey(in file: inout DevicesFile, at index: Int, create: Bool) throws -> PushPreviewKey? {
    let device = file.devices[index]
    let legacy = device.pushPreviewKey
    if let legacy, !legacy.isValid {
      throw DeviceStoreError.previewKeyUnavailable
    }
    if !create, device.pushPreviewKeyId == nil, legacy == nil {
      return nil
    }
    var bytes = try previewKeys.read(device: device.id)
    // A restarted --fixtures process has a fresh memory store and its own metadata file.
    // Its authenticated client can register again to obtain a new fixture key.
    let newFixtureKey = bytes == nil && create && fixturePairingCode != nil
    if bytes == nil {
      guard device.pushPreviewKeyId == nil || newFixtureKey,
            let candidate = legacy?.keyData ?? (create ? PushPreviewKey.generate().keyData : nil)
      else {
        throw DeviceStoreError.previewKeyUnavailable
      }
      try previewKeys.insertIfAbsent(candidate, device: device.id)
      bytes = try previewKeys.read(device: device.id)
      guard bytes == candidate else { throw DeviceStoreError.previewKeyUnavailable }
    }
    guard let bytes, bytes.count == PushPreviewKey.byteCount else { throw DeviceStoreError.previewKeyUnavailable }
    let key = PushPreviewKey(keyData: bytes)
    guard newFixtureKey || device.pushPreviewKeyId.map({ $0 == key.id }) ?? true,
          legacy?.keyData.map({ $0 == bytes }) ?? true else { throw DeviceStoreError.previewKeyUnavailable }
    if device.pushPreviewKeyId != key.id || legacy != nil {
      var updated = file
      updated.devices[index].pushPreviewKeyId = key.id
      updated.devices[index].pushPreviewKey = nil
      try save(updated)
      file = updated
    }
    return key
  }

  /// Forgets a token APNs rejected (410 Unregistered, 400 BadDeviceToken). The device stays paired.
  @discardableResult
  public func removePushToken(_ token: String) throws -> Bool {
    try withStoreLock {
      var devices = try loadDevices()
      var changed = false
      for index in devices.devices.indices where devices.devices[index].pushToken == token {
        devices.devices[index].pushToken = nil
        devices.devices[index].pushEnvironment = nil
        changed = true
      }
      if changed {
        try save(devices)
      }
      return changed
    }
  }
}

// MARK: - Files and hashing

extension DeviceStore {
  /// Atomic rename replaces the metadata inode. Lock a stable sibling for the whole
  /// read/modify/write transaction, including Keychain I/O by serve and the devices CLI.
  func withStoreLock<T>(_ operation: () throws -> T) throws -> T {
    let directory = devicesURL.deletingLastPathComponent()
    try SecureFile.ensureDirectory(directory)
    let fd = PlatformStat.openExclusiveLock(directory.appending(path: "devices.lock").path)
    guard fd >= 0 else { throw SecureFile.IOError(operation: "lock", code: PlatformC.lastErrno) }
    defer { _ = PlatformC.close(fd) }
    return try operation()
  }

  func loadDevices() throws -> DevicesFile {
    do {
      let data = try Data(contentsOf: devicesURL)
      return try WireCoding.decoder().decode(DevicesFile.self, from: data)
    } catch CocoaError.fileReadNoSuchFile {
      return DevicesFile()
    }
  }

  private func loadCodes() -> CodesFile {
    guard let data = try? Data(contentsOf: codesURL),
          var file = try? WireCoding.decoder().decode(CodesFile.self, from: data) else { return CodesFile() }
    let current = now()
    file.codes.removeAll { $0.expiresAt <= current }
    return file
  }

  func save(_ file: DevicesFile) throws {
    try writeDevices(WireCoding.encoder().encode(file), devicesURL)
  }

  private func save(_ file: CodesFile) throws {
    try SecureFile.write(WireCoding.encoder().encode(file), to: codesURL)
  }

  // MARK: Helpers

  static func normalize(_ code: String) -> String {
    code.uppercased().filter { $0.isLetter || $0.isNumber }
  }

  static func sha256(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
    let left = Array(lhs.utf8)
    let right = Array(rhs.utf8)
    guard left.count == right.count else { return false }
    var difference: UInt8 = 0
    for i in left.indices {
      difference |= left[i] ^ right[i]
    }
    return difference == 0
  }
}
