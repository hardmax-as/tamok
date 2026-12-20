import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

/// Several machines (TAM-55): the stored record per machine, the namespaced session key, and the migration of
/// the single pairing from before TAM-55.
@Suite(.timeLimit(.minutes(5)))
struct HostRecordTests {
  static let endpoint = endpoint("mac.example.ts.net")

  static func endpoint(_ host: String) -> HostEndpoint {
    do {
      return try HostEndpoint(userInput: host)
    } catch {
      preconditionFailure("test address \(host) did not parse")
    }
  }

  static func record(
    _ id: String,
    host: String = "mac.example.ts.net",
    name: String = "Mac",
    pairedAt: TimeInterval = 0
  ) -> HostRecord {
    HostRecord(
      id: id, endpoint: endpoint(host), deviceId: "device-\(id)", token: "token-\(id)", hostName: name,
      pairedAt: Date(timeIntervalSince1970: pairedAt)
    )
  }

  @Test func theNameIsTheUsersThenTheHostsThenTheAddress() {
    var record = Self.record("a", name: "Jakob's MacBook Pro")
    #expect(record.name == "Jakob's MacBook Pro")
    record.displayName = "Laptop"
    #expect(record.name == "Laptop")
    record.displayName = nil
    record.hostName = ""
    #expect(record.name == "mac.example.ts.net")
    #expect(HostRecord.cleanedDisplayName("  Mini  ", hostName: "Mac mini") == "Mini")
    #expect(HostRecord.cleanedDisplayName("   ", hostName: "Mac mini") == nil, "empty goes back to the host's name")
    #expect(HostRecord.cleanedDisplayName("Mac mini", hostName: "Mac mini") == nil)
    #expect(HostRecord.cleanedDisplayName(String(repeating: "x", count: 100), hostName: "m")?.count == 64)
  }

  @Test func recordsListOldestPairingFirstAndRoundTripAsJSON() throws {
    let records = [Self.record("b", pairedAt: 20), Self.record("c", pairedAt: 10), Self.record("a", pairedAt: 20)]
    #expect(HostRecord.ordered(records).map(\.id) == ["c", "a", "b"])
    var record = Self.record("x")
    record.pushKeyId = "0123456789abcdef"
    record.displayName = "Mini"
    let decoded = try JSONDecoder().decode(HostRecord.self, from: JSONEncoder().encode(record))
    #expect(decoded == record)
    #expect(HostRecord.newID() != HostRecord.newID())
    #expect(!HostRecord.newID().contains("/"), "host ids never contain the key separator")
  }

  @Test func theInMemoryStoreKeepsOneRecordPerID() throws {
    let store = InMemoryHostRecordStore([Self.record("a")])
    var renamed = Self.record("a")
    renamed.displayName = "Laptop"
    try store.save(renamed)
    try store.save(Self.record("b", pairedAt: 5))
    #expect(try store.loadAll().map(\.id) == ["a", "b"])
    #expect(try store.loadAll().first?.name == "Laptop")
    try store.delete(id: "a")
    #expect(try store.loadAll().map(\.id) == ["b"])
  }

  // MARK: - Session keys

  @Test func sessionKeysSplitAtTheFirstSlashAndNeverCollide() {
    let key = HostSessionKey(hostId: "host-a", sessionId: "tmux:default:%3/x")
    #expect(key.text == "host-a/tmux:default:%3/x")
    #expect(HostSessionKey(key.text) == key)
    #expect(HostSessionKey("no-separator") == nil)
    #expect(HostSessionKey("/session") == nil)
    #expect(HostSessionKey("host/") == nil)
    let other = HostSessionKey(hostId: "host-b", sessionId: "tmux:default:%3/x")
    #expect(key != other && key.text != other.text, "the same session id on two machines stays two sessions")
  }

  @Test func oldPinsMoveUnderTheMigratedMachine() {
    let pins = StoredSet.encode(["zmx:a", "herdr:pane-2"])
    let moved = StoredSet.decode(HostSessionKey.namespaced(storedSet: pins, hostId: "h1"))
    #expect(moved == ["h1/zmx:a", "h1/herdr:pane-2"])
    #expect(HostSessionKey.namespaced(storedSet: "", hostId: "h1").isEmpty)
  }

  // MARK: - Migration

  static let legacy = HostCredentials(endpoint: endpoint, deviceId: "dev-1", token: "secret", hostName: "mac")

  @Test func theSinglePairingBecomesTheFirstRecordWithoutPairingAgain() throws {
    let legacy = InMemoryCredentialStore(Self.legacy)
    let records = InMemoryHostRecordStore()
    let keys = InMemoryPushPreviewKeyStore()
    let key = PushPreviewKey(keyData: Data(repeating: 7, count: PushPreviewKey.byteCount))
    try keys.save(key)
    try keys.save(.simulatorTest)
    let outcome = HostRecordMigration.run(
      legacy: legacy, records: records, pushKeys: keys, now: Date(timeIntervalSince1970: 42), newID: { "new-id" }
    )
    let expected = HostRecord(
      id: "new-id", endpoint: Self.endpoint, deviceId: "dev-1", token: "secret", hostName: "mac",
      pushKeyId: key.id, pairedAt: Date(timeIntervalSince1970: 42)
    )
    #expect(outcome.records == [expected])
    #expect(outcome.migratedHostId == "new-id")
    #expect(try records.loadAll() == [expected], "saved in the record store")
    #expect(legacy.stored == nil, "the legacy item is gone once the record is saved")

    // Running again changes nothing.
    let again = HostRecordMigration.run(legacy: legacy, records: records, pushKeys: keys, newID: { "other" })
    #expect(again.records == [expected] && again.migratedHostId == nil)
  }

  @Test func aFailedSaveKeepsTheLegacyPairingForTheNextLaunch() {
    let legacy = InMemoryCredentialStore(Self.legacy)
    let records = InMemoryHostRecordStore()
    records.failsSaves = true
    let outcome = HostRecordMigration.run(legacy: legacy, records: records, pushKeys: nil, newID: { "id" })
    #expect(outcome.records.map(\.token) == ["secret"], "this launch still connects")
    #expect(outcome.migratedHostId == nil, "pins stay until the record is saved")
    #expect(legacy.stored == Self.legacy)
  }

  @Test func anAmbiguousOrMissingPushKeyIsLeftForTheHostToSendAgain() throws {
    let keys = InMemoryPushPreviewKeyStore()
    try keys.save(PushPreviewKey(keyData: Data(repeating: 1, count: PushPreviewKey.byteCount)))
    try keys.save(PushPreviewKey(keyData: Data(repeating: 2, count: PushPreviewKey.byteCount)))
    let outcome = HostRecordMigration.run(
      legacy: InMemoryCredentialStore(Self.legacy), records: InMemoryHostRecordStore(), pushKeys: keys
    )
    #expect(outcome.records.first?.pushKeyId == nil)
  }

  @Test func aLeftoverLegacyItemIsDeletedOnlyWhenARecordNamesIt() {
    let matching = InMemoryCredentialStore(Self.legacy)
    var record = Self.record("a")
    record.deviceId = "dev-1"
    _ = HostRecordMigration.run(legacy: matching, records: InMemoryHostRecordStore([record]), pushKeys: nil)
    #expect(matching.stored == nil)

    let unrelated = InMemoryCredentialStore(Self.legacy)
    let outcome = HostRecordMigration.run(
      legacy: unrelated, records: InMemoryHostRecordStore([Self.record("b")]), pushKeys: nil
    )
    #expect(unrelated.stored == Self.legacy, "never delete a secret the app cannot account for")
    #expect(outcome.records.map(\.id) == ["b"])
  }

  @Test func nothingToMigrateLeavesTheRecordsAlone() {
    let outcome = HostRecordMigration.run(
      legacy: InMemoryCredentialStore(), records: InMemoryHostRecordStore([Self.record("a")]), pushKeys: nil
    )
    #expect(outcome.records.map(\.id) == ["a"] && outcome.migratedHostId == nil)
  }
}
