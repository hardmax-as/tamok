import TamokClient
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct WorkspaceTests {
  private let ridge = FixtureMachine(id: "ridge", name: "Ridge")
  private let valley = FixtureMachine(id: "valley", name: "Valley")

  @Test func launchAndSelectCollidingRowsInBothLayouts() async throws {
    let workspace = Workspace(fixtures: [ridge, valley])
    await workspace.start(restoring: nil)
    try await eventually { workspace.inbox.sessions.count == 4 && workspace.hosts[0].store.lastSeq == 3 }
    #expect(workspace.selection == nil)
    let inbox = workspace.inbox
    let keys = Set(["ridge/review", "valley/review", "ridge/check", "valley/check"])
    for mode in [InboxMode.status, .folder] {
      let groups = workspace.groups(in: mode, inbox: inbox)
      let rows = groups.flatMap(\.sessions).map(\.id)
      #expect(Set(rows) == keys)
      #expect(rows.count == keys.count)
    }
    let waiting = workspace.groups(in: .status, inbox: inbox).first
    #expect(waiting?.title == "Needs you")
    #expect(waiting?.sessions.map(\.id) == ["ridge/review"])
    await expectReadOnly()

    for host in ["ridge", "valley"] {
      let key = HostSessionKey(hostId: host, sessionId: "review")
      workspace.select(key)
      #expect(workspace.detail?.host.id == key.hostId)
      #expect(workspace.detail?.session.id == key.sessionId)
      let origin = "\(host.capitalized) · review"
      try await eventually { workspace.detail?.screen == "\(origin) screen, pass 1." }
      #expect(workspace.detail?.entries.map(\.text) == ["\(origin) transcript."])
      await expectReadOnly()
    }
    await stop(workspace)
  }

  @Test func restoreBeforeSnapshotAndReconnectSelectedHost() async throws {
    let workspace = Workspace(fixtures: [ridge, valley])
    let key = HostSessionKey(hostId: "valley", sessionId: "review")
    await workspace.start(restoring: key.text)
    try await eventually { workspace.detail?.screen == "Valley · review screen, pass 1." }
    #expect(workspace.selection == key)
    #expect(workspace.detail?.entries.first?.text == "Valley · review transcript.")
    await expectReadOnly()

    let host = try #require(workspace.host("valley"))
    await host.setConnected(false)
    #expect(workspace.detail == nil)
    #expect(workspace.selection == key)
    #expect(workspace.inbox.sessions.allSatisfy { $0.id.hasPrefix("ridge/") })
    await host.setConnected(true)
    try await eventually { workspace.detail?.screen == "Valley · review screen, pass 2." }
    #expect(workspace.selection == key)
    let rows = workspace.inbox.sessions.map(\.id)
    #expect(Set(rows) == ["ridge/review", "ridge/check", "valley/review", "valley/map"])
    #expect(rows.count == 4)
    await expectReadOnly()
    await stop(workspace)
  }

  @Test func reconnectOtherHostLeavesOpenReaderAndRetiresOnlyItsStaleRow() async throws {
    let workspace = Workspace(fixtures: [ridge, valley])
    await workspace.start(restoring: "ridge/check")
    try await eventually { workspace.detail?.screen != nil && workspace.inbox.sessions.count == 4 }
    let unaffected = try #require(workspace.detail)
    let valleyHost = try #require(workspace.host("valley"))
    await valleyHost.setConnected(false)
    #expect(workspace.detail?.screen == unaffected.screen)
    await valleyHost.setConnected(true)
    try await eventually { workspace.inbox.origin(of: "valley/map") != nil }
    #expect(workspace.detail?.entries == unaffected.entries)
    #expect(workspace.detail?.host == unaffected.host)
    #expect(workspace.detail?.screen == unaffected.screen)
    #expect(workspace.inbox.origin(of: "valley/check") == nil)
    #expect(workspace.inbox.origin(of: "ridge/check") != nil)

    // Restoring the retired Valley session must never open the still-live Ridge copy.
    workspace.select(HostSessionKey("valley/check"))
    #expect(workspace.detail == nil)
    workspace.select(HostSessionKey("ridge/review"))
    workspace.select(HostSessionKey("valley/review"))
    try await eventually { workspace.detail?.screen == "Valley · review screen, pass 2." }
    #expect(workspace.detail?.entries.first?.text == "Valley · review transcript.")
    await expectReadOnly()
    await stop(workspace)
  }

  @Test func retiredSelectionNeverFallsThroughToOtherMachine() async throws {
    let workspace = Workspace(fixtures: [ridge, valley])
    await workspace.start(restoring: "ridge/check")
    try await eventually { workspace.detail?.screen == "Ridge · check screen, pass 1." }
    let host = try #require(workspace.host("ridge"))
    await host.setConnected(false)
    await host.setConnected(true)
    try await eventually { workspace.inbox.origin(of: "ridge/map") != nil }
    #expect(workspace.selection?.text == "ridge/check")
    #expect(workspace.detail == nil)
    #expect(workspace.inbox.origin(of: "valley/check") != nil)
    #expect(host.store.transcript(for: "check").isEmpty)
    #expect(host.store.screens["check"] == nil)
    await expectReadOnly()
    await stop(workspace)
  }

  @Test func desktopFocusFollowsTheKeyWindowAndOnlyItsFocusedHost() async throws {
    let workspace = Workspace(fixtures: [ridge, valley])
    await workspace.start(restoring: "ridge/review")
    try await eventually { workspace.focusedTerminal != nil && workspace.inbox.sessions.count == 4 }
    let focus = WorkspaceFocus()
    focus.update(workspace.focusedTerminal, active: true, keyWindow: true)
    try await waitForFocus("review", nil)
    workspace.layout.split()
    workspace.select(HostSessionKey(hostId: "valley", sessionId: "review"))
    focus.update(workspace.focusedTerminal, active: true, keyWindow: true)
    try await waitForFocus(nil, "review")
    focus.update(workspace.focusedTerminal, active: true, keyWindow: false)
    try await waitForFocus(nil, nil)
    focus.update(workspace.focusedTerminal, active: true, keyWindow: true)
    try await waitForFocus(nil, "review")
    focus.update(workspace.focusedTerminal, active: false, keyWindow: true, renew: true)
    try await waitForFocus(nil, nil)
    workspace.hideReaders()
    #expect(workspace.focusedTerminal == nil)
    await workspace.start(restoring: nil)
    workspace.select(HostSessionKey(hostId: LocalWorkspace.hostID, sessionId: "review"))
    #expect(workspace.focusedTerminal == nil)
    await stop(workspace)
  }

  private func waitForFocus(_ first: String?, _ second: String?) async throws {
    let deadline = ContinuousClock.now.advanced(by: Readiness.deadline)
    while ContinuousClock.now < deadline {
      let pair = await (ridge.focusedTerminal, valley.focusedTerminal)
      if pair == (first, second) {
        return
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("The hosts did not receive the expected focus reports.")
  }

  private func expectReadOnly() async {
    #expect(await ridge.rejectedFrameCount == 0)
    #expect(await valley.rejectedFrameCount == 0)
  }

  private func stop(_ workspace: Workspace) async {
    for host in workspace.hosts {
      await host.setConnected(false)
    }
    await expectReadOnly()
  }

  private func eventually(_ ready: () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: Readiness.deadline)
    while !ready(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(ready())
  }
}
