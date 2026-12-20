import Foundation
import TamokClient
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct PairedWorkspaceTests {
  @Test func rejectsInsecureRemoteAddressBeforeConnecting() async {
    let workspace = Workspace()
    do {
      try await workspace.pair(address: "http://mac.invalid", code: "")
      Issue.record("An insecure remote endpoint was accepted")
    } catch {
      #expect(error == .invalidHostURL)
    }
    #expect(workspace.hosts.isEmpty)
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["TAMOK_TEST_HOST"] != nil))
  func pairedReadersSurviveOneFixtureProcessRestart() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["TAMOK_TEST_HOST"])
    let binary = URL(filePath: path)
    let north = try DisposableHost(binary: binary, name: "North")
    defer { #expect(throws: Never.self) { try north.remove() } }
    let south = try DisposableHost(binary: binary, name: "South")
    defer { #expect(throws: Never.self) { try south.remove() } }
    let workspace = Workspace()
    await workspace.start(restoring: nil)
    try await north.start()
    do {
      try await workspace.pair(address: north.address, code: "invalid")
      Issue.record("A fixture accepted an invalid code")
    } catch {
      #expect(error == .codeRejected)
    }
    #expect(workspace.hosts.isEmpty)
    let northHost = try await pair(north, in: workspace)
    let northKey = HostSessionKey(hostId: northHost.id, sessionId: "fixture:auth")
    workspace.select(northKey)
    try await waitForReader(workspace, key: northKey, marker: "working…")
    try await eventually { !northHost.shellProbes.isEmpty }
    let probe = try #require(northHost.shellProbes.first)
    #expect(try await northHost.readManagedShell(at: probe) == nil)
    #expect(workspace.managedShellHosts.isEmpty)
    let northEntries = try #require(workspace.detail?.entries)

    // The two processes seed identical text and IDs. Their wire timestamps have one-second resolution.
    try await Task.sleep(for: .seconds(1))
    try await south.start()
    try await south.setAuthState("idle")
    let southHost = try await pair(south, in: workspace)
    let southKey = HostSessionKey(hostId: southHost.id, sessionId: "fixture:auth")
    workspace.layout.split()
    workspace.select(southKey)
    #expect(workspace.layout.visible.compactMap(\.key) == [northKey, southKey])
    try await waitForReader(workspace, key: southKey, marker: "ready")
    try await waitForReader(workspace, key: northKey, marker: "working…")
    let southEntries = try #require(workspace.detail?.entries)
    #expect(northEntries.map(\.text) == southEntries.map(\.text))
    #expect(northEntries.first?.timestamp != southEntries.first?.timestamp)
    try await verifyIndependentReads(workspace, northHost, southKey)
    try await verifyRestart(workspace, north, south, northEntriesDate: northEntries.first?.timestamp)
    try await verifySurvivor(workspace, south, northKey, southKey)
    try await verifyPairAgain(workspace, north, northKey)
    for host in workspace.hosts {
      await host.setConnected(false)
    }
    try await north.assertNoWrites()
    try await south.assertNoWrites()
  }

  private func verifyPairAgain(_ workspace: Workspace, _ north: DisposableHost, _ key: HostSessionKey) async throws {
    workspace.select(key)
    workspace.layout.split()
    let other = HostSessionKey(hostId: key.hostId, sessionId: "fixture:tests")
    workspace.select(other)
    await workspace.openFixtures()
    try await workspace.pair(address: north.address + "/", code: north.code)
    #expect(workspace.selection == other)
    #expect(workspace.hosts.filter { $0.endpoint != nil }.count == 2)
    #expect(workspace.hosts.filter { $0.endpoint == nil }.count == 2)
    try await waitForReader(workspace, key: key, marker: "working…")
    try await eventually { workspace.detail(for: other)?.screen?.contains("Allow Bash?") == true }
    #expect(workspace.inbox.origin(of: "ridge/review") != nil)
  }

  private func verifyIndependentReads(_ workspace: Workspace, _ north: WorkspaceHost, _ southKey: HostSessionKey)
    async throws
  {
    await north.setConnected(false)
    #expect(workspace.detail(for: workspace.layout.splits[0].selected?.key) == nil)
    #expect(workspace.selection == southKey)
    workspace.layout.newTab()
    let other = HostSessionKey(hostId: southKey.hostId, sessionId: "fixture:tests")
    workspace.select(other)
    try await eventually {
      workspace.detail?.session.id == other.sessionId &&
        workspace.detail?.entries.first?.text == "The checkout test fails about one run in five. Find out why." &&
        workspace.detail?.screen?.contains("Allow Bash?") == true
    }
    // Closing the right split's new tab shows its previous tab again.
    workspace.layout.close()
    #expect(workspace.selection == southKey && workspace.layout.splits.map(\.tabs.count) == [1, 1])
    await north.setConnected(true)
    try await eventually {
      workspace.inbox.origin(of: HostSessionKey(hostId: north.id, sessionId: "fixture:auth").text) != nil
    }
  }

  private func verifyRestart(
    _ workspace: Workspace, _ north: DisposableHost, _ south: DisposableHost, northEntriesDate: Date?
  ) async throws {
    let northPane = try #require(workspace.layout.splits.first?.selected)
    let northKey = try #require(northPane.key)
    let southKey = try #require(workspace.layout.splits.last?.selected?.key)
    workspace.layout.focus(northPane.id)
    try await waitForReader(workspace, key: northKey, marker: "working…")
    try await north.assertNoWrites()
    north.stop()
    try await eventually { workspace.detail == nil && workspace.inbox.origin(of: northKey.text) == nil }
    #expect(workspace.selection == northKey)
    #expect(workspace.inbox.origin(of: southKey.text) != nil)
    try await south.setAuthState("working")
    try await waitForReader(workspace, key: southKey, marker: "working…")
    try await north.start()
    try await waitForReader(workspace, key: northKey, marker: "working…")
    try await eventually {
      guard let timestamp = workspace.detail?.entries.first?.timestamp, let northEntriesDate else { return false }
      return timestamp > northEntriesDate
    }
    let keys = workspace.inbox.sessions.map(\.id)
    #expect(keys.contains(northKey.text) && keys.contains(southKey.text))
    #expect(Set(keys).count == keys.count)
    #expect(workspace.hosts.count == 2)
  }

  private func verifySurvivor(
    _ workspace: Workspace, _ south: DisposableHost, _ northKey: HostSessionKey, _ southKey: HostSessionKey
  ) async throws {
    #expect(workspace.selection == northKey)
    workspace.layout.close()
    #expect(workspace.layout.panes.compactMap(\.key) == [southKey] && !workspace.layout.isSplit)
    #expect(workspace.selection == southKey)
    try await south.setAuthState("idle")
    try await waitForReader(workspace, key: southKey, marker: "ready")
  }

  private func pair(_ fixture: DisposableHost, in workspace: Workspace) async throws -> WorkspaceHost {
    try await workspace.pair(address: fixture.address, code: fixture.code)
    let endpoint = try HostEndpoint(userInput: fixture.address)
    return try #require(workspace.hosts.first { $0.endpoint == endpoint })
  }

  private func waitForReader(_ workspace: Workspace, key: HostSessionKey, marker: String) async throws {
    try await eventually {
      let detail = workspace.detail(for: key)
      return workspace.layout.visible.contains { $0.key == key } && detail?.host.id == key.hostId &&
        detail?.entries.first?.text == "Move the auth check into a middleware and add tests." &&
        detail?.screen?.contains(marker) == true
    }
  }

  private func eventually(_ ready: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(15))
    while !ready(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(25))
    }
    try #require(ready(), sourceLocation: sourceLocation)
  }
}
