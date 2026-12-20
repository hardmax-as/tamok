import Foundation
@testable import TamokHost
import TamokProtocol
import Testing
#if canImport(Security)
  import Security
#endif

/// Create old JSON only when explicitly simulating an upgrade. Assertions expose comparisons
/// and field names, never the contents of device records, Keychain items or pairing responses.
private struct LegacyPair {
  let directory: URL
  let id = "dev-" + UUID().uuidString.lowercased()
  let token = UUID().uuidString
  let key = PushPreviewKey.generate()
  let pairedAt = Date(timeIntervalSince1970: 1_800_000_000)
  var file: URL {
    directory.appending(path: "devices.json")
  }

  init(withKey: Bool = true) throws {
    directory = try makeTempDirectory()
    var row: [String: Any] = [
      "id": id, "name": "Phone", "tokenSHA256": DeviceStore.sha256(token),
      "pairedAt": ISO8601DateFormatter().string(from: pairedAt),
      "pushEnvironment": "sandbox", "pushToken": PushFixtures.token,
    ]
    if withKey {
      row["pushPreviewKey"] = ["id": key.id, "key": key.key]
    }
    try SecureFile.write(JSONSerialization.data(withJSONObject: ["devices": [row]]), to: file)
  }
}

private func fields(_ file: URL) throws -> Set<String> {
  let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
  let rows = json?["devices"] as? [[String: Any]]
  guard let row = rows?.first else { throw CocoaError(.coderReadCorrupt) }
  return Set(row.keys)
}

@Suite(.timeLimit(.minutes(5)))
struct PushPreviewKeyStoreTests {
  @Test func freshPairStoresOnlyThePublicIDAndRevokeDeletesItsItem() async throws {
    let directory = try makeTempDirectory()
    let keys = FixturePreviewKeys()
    let store = DeviceStore(directory: directory, previewKeys: keys)
    let first = try await store.pair(code: store.createPairingCode().code, deviceName: "Phone")
    let second = try await store.pair(code: store.createPairingCode().code, deviceName: "Tablet")
    let file = directory.appending(path: "devices.json")
    #expect(try fields(file) == ["id", "name", "tokenSHA256", "pairedAt", "pushPreviewKeyId"])
    #expect(SecureFile.permissions(of: file) == 0o600)
    let reopened = DeviceStore(directory: directory, previewKeys: keys)
    let separate = first.pushKey?.isValid == true && second.pushKey?.isValid == true && first.pushKey != second.pushKey
    #expect(separate)
    let same = try await reopened.pushPreviewKey(deviceId: first.deviceId) == first.pushKey
    #expect(same)
    try await reopened.revoke(id: first.deviceId)
    let removed = keys.read(device: first.deviceId) == nil && keys.read(device: second.deviceId) == second.pushKey?
      .keyData
    #expect(removed)
    let unknown = try await reopened.pushPreviewKey(deviceId: first.deviceId) == nil
    #expect(unknown)
  }

  @Test func interruptedMetadataCommitKeepsLegacyBytesAndRetriesTheSameItem() async throws {
    let old = try LegacyPair()
    defer { try? FileManager.default.removeItem(at: old.directory) }
    let original = try Data(contentsOf: old.file)
    let keys = FixturePreviewKeys()
    let failing = DeviceStore(directory: old.directory, previewKeys: keys) { _, _ in
      throw CocoaError(.fileWriteUnknown)
    }
    await #expect(throws: CocoaError.self) { _ = try await failing.pushPreviewKey(deviceId: old.id) }
    let unchanged = try Data(contentsOf: old.file) == original
    let transferred = keys.read(device: old.id) == old.key.keyData
    #expect(unchanged && transferred)

    let reopened = DeviceStore(directory: old.directory, previewKeys: keys)
    try await reopened.recoverPreviewKeys()
    let committed = try Data(contentsOf: old.file)
    try await reopened.recoverPreviewKeys()
    let idempotent = try Data(contentsOf: old.file) == committed
    #expect(idempotent)
    #expect(try fields(old.file) == [
      "id",
      "name",
      "tokenSHA256",
      "pairedAt",
      "pushToken",
      "pushEnvironment",
      "pushPreviewKeyId",
    ])
    let row = await reopened.authenticate(token: old.token)
    let identity = row?.id == old.id && row?.pairedAt == old.pairedAt && row?.name == "Phone" &&
      row?.pushPreviewKeyId == old.key.id
    #expect(identity)
    let key = try await reopened.pushPreviewKey(deviceId: old.id)
    let target = await reopened.pushTargets().first
    let registration = key == old.key && target?.deviceId == old.id && target?.token == PushFixtures.token &&
      target?.environment == .sandbox
    #expect(registration)
    let payload = try #require(PushPreviewPayloadTests.message().payload(for: target?.previewKey))
    let envelope = try #require(try PushPreviewPayloadTests.envelope(payload))
    let decrypts = PushPreviewCrypto.open(envelope, with: old.key) == PushPreviewPayloadTests.content
    #expect(decrypts)
  }

  @Test func conflictingItemIsNeverOverwrittenOrUsedForAnotherDevice() async throws {
    let old = try LegacyPair()
    defer { try? FileManager.default.removeItem(at: old.directory) }
    let keys = FixturePreviewKeys()
    let other = PushPreviewKey.generate()
    try keys.insertIfAbsent(#require(other.keyData), device: old.id)
    let store = DeviceStore(directory: old.directory, previewKeys: keys)
    await #expect(throws: DeviceStoreError.previewKeyUnavailable) {
      _ = try await store.pushPreviewKey(deviceId: old.id)
    }
    let generic = await store.pushTargets().map { $0.previewKey == nil } == [true]
    #expect(generic)
    let unchanged = keys.read(device: old.id) == other.keyData
    #expect(unchanged)
    #expect(try fields(old.file).contains("pushPreviewKey"))
  }

  @Test func simultaneousStoresProvisionOnePreTAM30KeyAndKeepOtherUpdates() async throws {
    let old = try LegacyPair(withKey: false)
    defer { try? FileManager.default.removeItem(at: old.directory) }
    let keys = FixturePreviewKeys()
    let stores = (0 ..< 12).map { _ in DeviceStore(directory: old.directory, previewKeys: keys) }
    try await withThrowingTaskGroup(of: Bool.self) { group in
      for store in stores {
        group.addTask {
          let key = try await store.pushPreviewKey(deviceId: old.id)
          let pair = try await store.pair(code: store.createPairingCode().code, deviceName: "Other")
          return key?.keyData == keys.read(device: old.id) && pair.pushKey?.isValid == true
        }
      }
      for try await matched in group {
        #expect(matched)
      }
    }
    #expect(await stores[0].list().count == stores.count + 1)
    #expect(try fields(old.file).contains("pushPreviewKeyId"))
  }
}

#if canImport(Security)
  private struct DisposableKeychain {
    let file: SecKeychain
    let password = Data(UUID().uuidString.utf8)
    let keys: KeychainPreviewKeys

    init(directory: URL) throws {
      let path = directory.appending(path: "preview.keychain").path
      keys = KeychainPreviewKeys(disposablePath: path)
      var created: SecKeychain?
      let status = password.withUnsafeBytes {
        SecKeychainCreate(path, UInt32($0.count), $0.baseAddress, false, nil, &created)
      }
      guard status == errSecSuccess, let created else { throw DeviceStoreError.previewKeyUnavailable }
      file = created
    }

    func unlock() throws {
      let status = password.withUnsafeBytes { SecKeychainUnlock(file, UInt32($0.count), $0.baseAddress, true) }
      try #require(status == errSecSuccess)
    }
  }

  extension PushPreviewKeyStoreTests {
    @Test func lockedFileKeychainGivesGenericPushAndRecoversWithoutRepairing() async throws {
      let old = try LegacyPair()
      defer { try? FileManager.default.removeItem(at: old.directory) }
      let chain = try DisposableKeychain(directory: old.directory)
      defer { #expect(SecKeychainDelete(chain.file) == errSecSuccess) }
      let store = DeviceStore(directory: old.directory, previewKeys: chain.keys)
      try #require(SecKeychainLock(chain.file) == errSecSuccess)
      try await store.recoverPreviewKeys()
      let pair = try await store.pair(code: store.createPairingCode().code, deviceName: "Other")
      let pairedWithoutPreview = pair.pushKey == nil && pair.deviceId != old.id
      #expect(pairedWithoutPreview)
      await #expect(throws: DeviceStoreError.previewKeyUnavailable) {
        _ = try await store.pushPreviewKey(deviceId: old.id)
      }
      #expect(try fields(old.file).contains("pushPreviewKey"))
      let targets = await store.pushTargets()
      let fallback = targets.count == 1 && targets.first?.previewKey == nil && targets.first?.deviceId == old.id
      #expect(fallback)

      try chain.unlock()
      try await store.recoverPreviewKeys()
      let recovered = try await store.pushPreviewKey(deviceId: old.id) == old.key
      #expect(recovered)
      let other = try await store.pushPreviewKey(deviceId: pair.deviceId)
      let distinct = other?.isValid == true && other != old.key
      #expect(distinct)
      // A duplicate insert must preserve the bytes already held by the original phone.
      try chain.keys.insertIfAbsent(#require(other?.keyData), device: old.id)
      let original = try chain.keys.read(device: old.id) == old.key.keyData
      #expect(original)
      #expect(try !fields(old.file).contains("pushPreviewKey"))

      try #require(SecKeychainLock(chain.file) == errSecSuccess)
      await #expect(throws: DeviceStoreError.previewKeyUnavailable) { try await store.revoke(id: old.id) }
      #expect(await !store.contains(id: old.id))
      try chain.unlock()
      let restarted = DeviceStore(directory: old.directory, previewKeys: chain.keys)
      try await restarted.recoverPreviewKeys()
      let correctDeletion = try chain.keys.read(device: old.id) == nil && chain.keys
        .read(device: pair.deviceId) == other?
        .keyData
      #expect(correctDeletion)
      #expect(try await !restarted.revoke(id: old.id))
    }
  }

  extension PushPreviewKeyStoreTests {
    @Test func legacySocketReceivesAStableRefusalThenTheOriginalKey() async throws {
      let old = try LegacyPair()
      defer { try? FileManager.default.removeItem(at: old.directory) }
      let chain = try DisposableKeychain(directory: old.directory)
      defer { #expect(SecKeychainDelete(chain.file) == errSecSuccess) }
      try #require(SecKeychainLock(chain.file) == errSecSuccess)
      let host = try await TestHost.start(previewKeys: chain.keys, directory: old.directory)
      let client = host.connect(token: old.token)
      try await client.hello(deviceId: old.id)
      try await client.send(.registerPushToken(token: PushFixtures.otherToken, environment: .production))
      let refused = try await client.receive { frame -> Bool? in
        if case let .error(error) = frame {
          return error == WireError(code: .adapterFailed, message: "Push preview key unavailable")
        }
        return nil
      }
      #expect(refused)
      let generic = await host.runtime.devices.pushTargets().first
      let registered = generic?.previewKey == nil && generic?.token == PushFixtures.otherToken
      #expect(registered)

      try chain.unlock()
      try await client.send(.registerPushToken(token: PushFixtures.otherToken, environment: .production))
      let sameKey = try await client.receive { frame -> Bool? in
        if case let .pushKey(key) = frame {
          return key == old.key
        }
        return nil
      }
      #expect(sameKey)
      client.close()
      await host.stop()
    }
  }
#endif

extension PushPreviewKeyStoreTests {
  @Test func aMissingCommittedItemKeepsItsReferenceAndAnExplicitFixtureCanRestart() async throws {
    let old = try LegacyPair()
    defer { try? FileManager.default.removeItem(at: old.directory) }
    let keys = FixturePreviewKeys()
    let store = DeviceStore(directory: old.directory, previewKeys: keys)
    try await store.recoverPreviewKeys()
    keys.remove(device: old.id)
    await #expect(throws: DeviceStoreError.previewKeyUnavailable) {
      _ = try await store.pushPreviewKey(deviceId: old.id)
    }
    let keepsID = await store.list().first?.pushPreviewKeyId == old.key.id && keys.read(device: old.id) == nil
    #expect(keepsID)

    let fixtureCode = UUID().uuidString
    let fixture = DeviceStore(directory: old.directory, fixturePairingCode: fixtureCode)
    let paired = try await fixture.pair(code: fixtureCode, deviceName: "Fixture")
    let freshProcess = DeviceStore(directory: old.directory, fixturePairingCode: fixtureCode)
    let next = try await freshProcess.pushPreviewKey(deviceId: paired.deviceId)
    let separate = next?.isValid == true && next != paired.pushKey && next != old.key
    #expect(separate)
    #expect(await !freshProcess.contains(id: old.id))
    #expect(await !store.contains(id: paired.deviceId))
    #expect(try fields(old.directory.appending(path: "fixture-devices.json")) ==
      ["id", "name", "tokenSHA256", "pairedAt", "pushPreviewKeyId"])
  }
}

private struct RefuseReadback: DevicePreviewKeys {
  let items = FixturePreviewKeys()
  func read(device: String) throws -> Data? {
    guard items.read(device: device) == nil else { throw DeviceStoreError.previewKeyUnavailable }
    return nil
  }

  func insertIfAbsent(_ bytes: Data, device: String) {
    items.insertIfAbsent(bytes, device: device)
  }

  func remove(device: String) {
    items.remove(device: device)
  }
}

extension PushPreviewKeyStoreTests {
  @Test func anUnverifiedInsertPreservesTheLegacyRecord() async throws {
    let old = try LegacyPair()
    defer { try? FileManager.default.removeItem(at: old.directory) }
    let before = try Data(contentsOf: old.file)
    let keys = RefuseReadback()
    let store = DeviceStore(directory: old.directory, previewKeys: keys)
    await #expect(throws: DeviceStoreError.previewKeyUnavailable) {
      _ = try await store.pushPreviewKey(deviceId: old.id)
    }
    let preserved = try Data(contentsOf: old.file) == before && keys.items.read(device: old.id) == old.key.keyData
    #expect(preserved)
    let restarted = DeviceStore(directory: old.directory, previewKeys: keys.items)
    let recovered = try await restarted.pushPreviewKey(deviceId: old.id) == old.key
    #expect(recovered)
  }

  #if !canImport(Security)
    @Test func linuxPreviewKeysHonorTamokDataDirAndRejectSymlinksOrLoosePermissions() throws {
      let dir = try makeTempDirectory()
      defer { try? FileManager.default.removeItem(at: dir) }
      let customDataDir = dir.appending(path: "custom-data", directoryHint: .isDirectory)
      let store = KeychainPreviewKeys(environment: ["TAMOK_DATA_DIR": customDataDir.path])
      let keyURL = try store.resolvedFileURL()
      #expect(keyURL.path == customDataDir.appending(path: "preview-keys.json").path)

      let secret = try #require(PushPreviewKey.generate().keyData)
      try store.insertIfAbsent(secret, device: "dev-1")
      #expect(try store.read(device: "dev-1") == secret)
      #expect(SecureFile.permissions(of: keyURL) == 0o600)

      // Loose permissions (0644) must be refused on read.
      try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: keyURL.path)
      #expect(throws: DeviceStoreError.previewKeyUnavailable) {
        _ = try store.read(device: "dev-1")
      }

      // Symlink at preview-keys.json must be refused on read.
      let decoy = dir.appending(path: "decoy.json")
      try Data("{}".utf8).write(to: decoy)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: decoy.path)
      try FileManager.default.removeItem(at: keyURL)
      try FileManager.default.createSymbolicLink(atPath: keyURL.path, withDestinationPath: decoy.path)
      #expect(throws: DeviceStoreError.previewKeyUnavailable) {
        _ = try store.read(device: "dev-1")
      }
    }
  #endif
}
