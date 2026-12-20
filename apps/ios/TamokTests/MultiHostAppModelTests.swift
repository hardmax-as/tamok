import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// Several machines in one app (TAM-55): the upgrade from one pairing, adding, re-pairing, renaming and removing
/// machines, and the per-machine push keys. Never the real Keychain.
@Suite(.timeLimit(.minutes(5)))
struct MultiHostAppModelTests {
  func defaults() -> UserDefaults {
    UserDefaults(suiteName: "tamok-multihost-\(UUID().uuidString)") ?? .standard
  }

  func endpoint(_ host: String) throws -> HostEndpoint {
    try HostEndpoint(userInput: host)
  }

  func reply(_ name: String, device: String = "dev", key: PushPreviewKey? = nil) -> PairResponse {
    PairResponse(deviceId: device, token: "token-\(name)", hostName: name, pushKey: key)
  }

  @Test func anUpgradeKeepsTheSinglePairingAndItsPins() throws {
    let defaults = defaults()
    defaults.set(StoredSet.encode(["zmx:a", "herdr:pane-2"]), forKey: InboxStorageKey.pinned)
    let legacy = try InMemoryCredentialStore(
      HostCredentials(endpoint: endpoint("mac.example.ts.net"), deviceId: "d", token: "t", hostName: "mac")
    )
    let records = InMemoryHostRecordStore()
    let model = AppModel(credentialStore: legacy, hostStore: records, defaults: defaults)

    #expect(model.phase == .connected && !model.isOnboarding, "no new pairing asked for")
    let record = try #require(try records.loadAll().first)
    #expect(record.token == "t" && record.deviceId == "d" && record.hostName == "mac")
    #expect(legacy.stored == nil)
    #expect(model.hosts.map(\.id) == [record.id])
    let pins = StoredSet.decode(defaults.string(forKey: InboxStorageKey.pinned) ?? "")
    #expect(pins == ["\(record.id)/zmx:a", "\(record.id)/herdr:pane-2"])

    // The next launch reads the record and leaves the pins alone.
    let again = AppModel(credentialStore: legacy, hostStore: records, defaults: defaults)
    #expect(again.hosts.map(\.id) == [record.id])
    #expect(StoredSet.decode(defaults.string(forKey: InboxStorageKey.pinned) ?? "") == pins)
  }

  @Test func pairingAnotherMachineAddsItAndTheSameAddressReplacesItsPairing() throws {
    let records = InMemoryHostRecordStore()
    let keys = InMemoryPushPreviewKeyStore()
    let model = AppModel(
      credentialStore: InMemoryCredentialStore(), hostStore: records, defaults: defaults(), pushKeys: keys
    )
    let laptopKey = PushPreviewKey.generate()
    let miniKey = PushPreviewKey.generate()
    try model.addPairing(
      endpoint: endpoint("mbp.example.ts.net"), reply: reply("MacBook Pro", key: laptopKey),
      now: Date(timeIntervalSince1970: 1)
    )
    try model.addPairing(
      endpoint: endpoint("mini.example.ts.net"), reply: reply("Mac mini", key: miniKey),
      now: Date(timeIntervalSince1970: 2)
    )
    #expect(model.hosts.map(\.name) == ["MacBook Pro", "Mac mini"])
    #expect(try records.loadAll().map(\.pushKeyId) == [laptopKey.id, miniKey.id])
    #expect(keys.key(id: laptopKey.id) != nil && keys.key(id: miniKey.id) != nil)
    #expect(model.onboardingHost?.name == "Mac mini", "the onboarding's last steps set up the new machine")

    let miniId = model.hosts[1].id
    model.rename(hostId: miniId, to: "Mini")
    let rotated = PushPreviewKey.generate()
    try model.addPairing(
      endpoint: endpoint("mini.example.ts.net"), reply: reply("Mac mini", device: "dev-2", key: rotated)
    )
    #expect(model.hosts.count == 2, "pairing a known address again replaces it")
    #expect(model.hosts[1].id == miniId && model.hosts[1].name == "Mini", "same id and name, so pins stay")
    #expect(model.hosts[1].record?.deviceId == "dev-2")
    #expect(keys.key(id: miniKey.id) == nil && keys.key(id: rotated.id) != nil, "the old key is gone")
  }

  @Test func renameIsOnlyOnThisPhoneAndEmptyGoesBackToTheMachinesName() throws {
    let records = InMemoryHostRecordStore()
    let model = AppModel(credentialStore: InMemoryCredentialStore(), hostStore: records, defaults: defaults())
    try model.addPairing(endpoint: endpoint("mini.example.ts.net"), reply: reply("Mac mini"))
    let id = try #require(model.hosts.first?.id)
    model.rename(hostId: id, to: "  Basement  ")
    #expect(model.hosts.first?.name == "Basement")
    #expect(try records.loadAll().first?.displayName == "Basement")
    model.rename(hostId: id, to: "")
    #expect(model.hosts.first?.name == "Mac mini")
  }

  @Test func removingOneMachineKeepsTheOthersAndTheirKeys() async throws {
    let records = InMemoryHostRecordStore()
    let keys = InMemoryPushPreviewKeyStore()
    let model = AppModel(
      credentialStore: InMemoryCredentialStore(), hostStore: records, defaults: defaults(), pushKeys: keys
    )
    let laptopKey = PushPreviewKey.generate()
    let miniKey = PushPreviewKey.generate()
    try model.addPairing(endpoint: endpoint("mbp.example.ts.net"), reply: reply("MacBook Pro", key: laptopKey))
    try model.addPairing(endpoint: endpoint("mini.example.ts.net"), reply: reply("Mac mini", key: miniKey))
    let mini = try #require(model.hosts.last?.id)

    await model.remove(hostId: mini)
    #expect(model.hosts.map(\.name) == ["MacBook Pro"])
    #expect(try records.loadAll().map(\.hostName) == ["MacBook Pro"])
    #expect(keys.key(id: miniKey.id) == nil && keys.key(id: laptopKey.id) != nil)
    #expect(model.phase == .connected)

    model.forget(hostId: model.hosts[0].id)
    #expect(
      model.hosts.isEmpty && model.phase == .welcome && model.isOnboarding,
      "the last machine gone brings the onboarding back"
    )
  }

  @Test func aNewKeyFromAMachineIsRememberedAsThatMachines() throws {
    let records = InMemoryHostRecordStore()
    let keys = InMemoryPushPreviewKeyStore()
    let model = AppModel(
      credentialStore: InMemoryCredentialStore(), hostStore: records, defaults: defaults(), pushKeys: keys
    )
    let old = PushPreviewKey.generate()
    try keys.save(old)
    try model.addPairing(endpoint: endpoint("mini.example.ts.net"), reply: reply("Mac mini", key: old))
    let id = try #require(model.hosts.first?.id)
    let new = PushPreviewKey.generate()
    try keys.save(new)
    model.didReceivePushKey(new, hostId: id)
    #expect(model.hosts.first?.record?.pushKeyId == new.id)
    #expect(try records.loadAll().first?.pushKeyId == new.id)
    #expect(keys.key(id: old.id) == nil)
    #expect(model.hosts.first?.routingHost.pushKeyId == new.id, "push routing breaks ties with it")
  }

  @Test func theDemoInboxResolvesSessionsOnBothMachines() async throws {
    let defaults = defaults()
    defaults.set(true, forKey: AppModel.demoDefaultsKey)
    let model = AppModel(
      credentialStore: InMemoryCredentialStore(),
      hostStore: InMemoryHostRecordStore(),
      defaults: defaults
    )
    defer { model.stopDemo() }
    try #require(await waitFor { haveBothInitialSnapshots(model.hosts.map(\.store)) })
    let merged = InboxMerge.merge(model.hosts.map(\.inboxSource))
    #expect(merged.sessions.contains { $0.id == "demo-mbp/demo-auth" })
    #expect(merged.sessions.contains { $0.id == "demo-mini/mini-backup" })
    #expect(model.resolve("demo-mini/mini-backup")?.host.name == "Mac mini")
    #expect(model.resolve("demo-mini/mini-backup")?.sessionId == "mini-backup")
    #expect(model.resolve("gone/mini-backup") == nil)
  }

  @Test func bothInitialSnapshotsAreRequiredEvenWhenTheMiniArrivesFirst() {
    let laptop = HostStore()
    let mini = HostStore()
    let stores = [laptop, mini]
    #expect(!haveBothInitialSnapshots(stores))
    mini.apply(.snapshot(seq: 1, sessions: []))
    #expect(!haveBothInitialSnapshots(stores))
    laptop.apply(.snapshot(seq: 1, sessions: []))
    #expect(haveBothInitialSnapshots(stores))
  }

  private func haveBothInitialSnapshots(_ stores: [HostStore]) -> Bool {
    stores.count == 2 && stores.allSatisfy { $0.lastSeq != nil }
  }

  func waitFor(_ condition: () -> Bool) async -> Bool {
    for _ in 0 ..< 200 {
      if condition() {
        return true
      }
      try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
  }
}

@Suite(.timeLimit(.minutes(5)))
struct KeychainHostRecordStoreTests {
  @Test func roundTripsSeveralMachinesAndDeletesOne() throws {
    let store = KeychainHostRecordStore(service: "com.hardmax.tamok.tests.hosts.\(UUID().uuidString)")
    let endpoint = try HostEndpoint(userInput: "mac.example.ts.net")
    let first = HostRecord(
      id: "a", endpoint: endpoint, deviceId: "d1", token: "secret-1", hostName: "MacBook Pro",
      pairedAt: Date(timeIntervalSince1970: 1)
    )
    var second = first
    second.id = "b"
    second.hostName = "Mac mini"
    second.pairedAt = Date(timeIntervalSince1970: 2)
    #expect(try store.loadAll().isEmpty)
    try store.save(second)
    try store.save(first)
    #expect(try store.loadAll() == [first, second])
    second.displayName = "Mini"
    try store.save(second)
    #expect(try store.loadAll().last?.name == "Mini")
    try store.delete(id: "a")
    #expect(try store.loadAll().map(\.id) == ["b"])
    try store.delete(id: "b")
    #expect(try store.loadAll().isEmpty)
  }
}
