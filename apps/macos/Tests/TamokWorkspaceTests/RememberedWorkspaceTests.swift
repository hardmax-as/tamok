import Foundation
import TamokClient
@testable import TamokWorkspace
import Testing

private final class TestRecords: WorkspaceRecordStoring {
  var saved: [String: SavedWorkspaceHost] = [:]
  var failMutation = false
  var failLoad = false
  struct Failure: Error {}

  func load() throws -> [SavedWorkspaceHost] {
    if failLoad {
      throw Failure()
    }
    return Array(saved.values)
  }

  func save(_ record: HostRecord) throws {
    if failMutation {
      throw Failure()
    }
    saved[record.id] = SavedWorkspaceHost(id: record.id, endpoint: record.endpoint, record: record)
  }

  func delete(id: String) throws {
    if failMutation {
      throw Failure()
    }
    saved.removeValue(forKey: id)
  }
}

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct RememberedWorkspaceTests {
  @Test(.enabled(if: ProcessInfo.processInfo.environment["TAMOK_TEST_HOST"] != nil))
  func rememberedSplitReopensOfflineRecoversAndForgetsOnlyOneHost() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["TAMOK_TEST_HOST"])
    let north = try DisposableHost(binary: URL(filePath: path), name: "North")
    defer { try? north.remove() }
    let south = try DisposableHost(binary: URL(filePath: path), name: "South")
    defer { try? south.remove() }
    let records = TestRecords()
    let suite = "local.tamok.test." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let first = Workspace(records: records, defaults: defaults)
    await first.start(restoring: nil)
    try await north.start()
    try await south.start()
    try await south.setAuthState("idle")
    let northHost = try await pair(north, first, remember: true)
    let southHost = try await pair(south, first, remember: true)
    let left = HostSessionKey(hostId: northHost.id, sessionId: "fixture:auth")
    let right = HostSessionKey(hostId: southHost.id, sessionId: left.sessionId)
    first.select(right)
    first.layout.newTab()
    first.select(left)
    first.layout.split()
    first.select(right)
    let original = first.layout
    first.hideReaders()
    await first.start(restoring: nil)
    #expect(first.layout == original)
    try await readersReady(first, left, right)
    await northHost.setConnected(false)
    await southHost.setConnected(false)
    try await north.assertNoWrites()
    north.stop()
    let second = Workspace(records: records, defaults: defaults)
    await second.start(restoring: nil)
    #expect(second.layout == original)
    try await wait { second.detail(for: right)?.screen?.contains("ready") == true }
    #expect(second.detail(for: left) == nil)
    try await north.start()
    try await readersReady(second, left, right)
    let restored = try #require(second.host(left.hostId))
    await second.forget(restored)
    #expect(!restored.enabled && second.host(left.hostId) == nil)
    #expect(second.layout.splits[0].selected?.key == nil && second.selection == right)
    #expect(second.detail(for: right)?.screen?.contains("ready") == true)
    #expect(Set(records.saved.keys) == [right.hostId])
    try await north.assertNoWrites()
    try await south.assertNoWrites()
    let remaining = try #require(second.host(right.hostId))
    await remaining.setConnected(false)
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["TAMOK_TEST_HOST"] != nil))
  func replacementFailuresUnavailableCredentialsAndTemporaryRelaunch() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["TAMOK_TEST_HOST"])
    let fixture = try DisposableHost(binary: URL(filePath: path), name: "North")
    defer { try? fixture.remove() }
    try await fixture.start()
    let records = TestRecords()
    let first = Workspace(records: records)
    await first.start(restoring: nil)
    let temp = try await pair(fixture, first, remember: false)
    #expect(records.saved.isEmpty)
    let key = HostSessionKey(hostId: temp.id, sessionId: "fixture:auth")
    first.select(key)
    records.failMutation = true
    let failure = try await first.pair(address: fixture.address, code: fixture.code, remember: true)
    #expect(failure == .storageFailure && first.host(temp.id) === temp)
    records.failMutation = false
    let saved = try await pair(fixture, first, remember: true)
    #expect(saved.id == temp.id && saved.remembered)
    records.failMutation = true
    await first.forget(saved)
    #expect(first.host(temp.id) === saved && first.storageMessage != nil)
    let failedDemotion = try await first.pair(address: fixture.address, code: fixture.code)
    #expect(failedDemotion == .storageFailure && first.host(temp.id) === saved)
    records.failMutation = false
    let deviceID = try #require(records.saved[temp.id]?.record?.deviceId)
    try await wait { saved.store.connection.isLive }
    let connection = try #require(saved.connection)
    // A device that revokes itself never gets its reply: the host checks pairing before every outgoing frame, drops
    // the queued `settings` and `writeResult` once the revocation is saved, and closes the connection as unpaired.
    // Workspace says to pair again at once, without a retry first.
    await #expect(throws: ConnectionError.unauthorized) { try await connection.revokeDevice(deviceID) }
    try await wait { saved.store.connection == .unauthorized }
    #expect(saved.status == "Pair again using Add Remote Mac.")
    await saved.setConnected(false)
    await saved.setConnected(true)
    try await wait { saved.store.connection == .unauthorized }
    #expect(first.detail == nil && first.selection == key)
    await saved.setConnected(false)

    let second = Workspace(records: records)
    let endpoint = try HostEndpoint(userInput: fixture.address)
    records.saved[temp.id] = SavedWorkspaceHost(id: temp.id, endpoint: endpoint, record: nil)
    await second.start(restoring: first.layout.saved)
    #expect(second.host(temp.id)?.canConnect == false && second.selection == key && second.detail == nil)
    let replacement = try await pair(fixture, second, remember: true)
    #expect(replacement.id == temp.id)
    try await wait { second.detail?.screen != nil }
    let temporary = try await pair(fixture, second, remember: false)
    #expect(temporary.id == temp.id && records.saved.isEmpty)
    await temporary.setConnected(false)
    let fresh = Workspace(records: records)
    await fresh.start(restoring: second.layout.saved)
    #expect(fresh.hosts.isEmpty && fresh.selection == nil)
    try await fixture.assertNoWrites(revokedDevice: deviceID)
  }

  @Test func inaccessibleInventoryPreservesLayoutForRecovery() async {
    let records = TestRecords()
    records.failLoad = true
    let workspace = Workspace(records: records)
    await workspace.start(restoring: "missing/session")
    #expect(workspace.selection?.text == "missing/session")
    #expect(workspace.storageMessage != nil && !workspace.canRemember)
    #expect(workspace.hosts.isEmpty && workspace.detail == nil)
  }

  private func pair(_ server: DisposableHost, _ workspace: Workspace, remember: Bool) async throws -> WorkspaceHost {
    let outcome = try await workspace.pair(address: server.address, code: server.code, remember: remember)
    try #require(outcome == .connected)
    let endpoint = try HostEndpoint(userInput: server.address)
    return try #require(workspace.hosts.first { $0.endpoint == endpoint })
  }

  private func readersReady(_ workspace: Workspace, _ left: HostSessionKey, _ right: HostSessionKey) async throws {
    try await wait {
      workspace.detail(for: left)?.screen?.contains("working…") == true &&
        workspace.detail(for: right)?.screen?.contains("ready") == true &&
        workspace.detail(for: left)?.entries.isEmpty == false && workspace.detail(for: right)?.entries.isEmpty == false
    }
  }

  private func wait(_ ready: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(20))
    while !ready(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(25))
    }
    try #require(ready(), sourceLocation: sourceLocation)
  }
}
