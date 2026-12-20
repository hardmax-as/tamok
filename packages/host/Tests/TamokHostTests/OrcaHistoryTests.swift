import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct OrcaHistoryTests {
  @Test func heldOrcaHookCannotReachAnotherTerminalInTheSameFolder() async throws {
    let host = try await TestHost.start(hookTimeout: .seconds(30))
    defer { Task { await host.stop() } }
    let registry = host.runtime.registry
    let broker = host.runtime.broker
    let row = SessionSummary(
      id: "place", title: "Orca", agent: "claude", agentSessionID: "native-a",
      source: "orca", cwd: "/example", state: .working, statusSource: .stateFile, updatedAt: Date()
    )
    var other = row
    other.source = "tmux"
    other.id = "pane"
    other.agentSessionID = nil
    await registry.register(FixtureSource(id: "orca", sessions: [row]))
    await registry.register(FixtureSource(id: "tmux", sessions: [other]))
    await registry.refreshAll()
    let hook = ClaudePermissionHook(sessionID: "native-a", cwd: "/example", toolName: "Read", toolInput: .object([:]))
    let pending = Task { await broker.hold(hook, zmxSession: nil) }
    defer { pending.cancel() }
    try await eventually { await !broker.held.isEmpty }
    await registry.recompute()
    let held = try #require(await broker.held.first)
    for id in ["tmux:pane", "orca:place"] {
      let session = try #require(await registry.session(id))
      #expect(session.pendingPermission == nil && !session.capabilities.contains(.answerPermission))
      guard case .stale = await registry.permissionOwner(sessionID: id, permissionID: held.request.id) else {
        Issue.record("An unrelated session claimed the held permission")
        continue
      }
    }
    #expect(await registry.session("hook:native-a") == nil)
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    try await client.send(.answerPermission(
      requestId: "wrong-pane",
      sessionId: "tmux:pane",
      permissionId: held.request.id,
      decision: .allow
    ))
    #expect(try await client.receive { $0.writeResult("wrong-pane") }?.code == .stalePrompt)
    #expect(await broker.owns(permissionID: held.request.id))
  }
}

extension OrcaHistoryTests {
  @Test(arguments: [false, true])
  func unmatchedClaudeApprovalIsAdvisoryEvenAfterACodexSignal(_ orcaRunning: Bool) async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let registry = host.runtime.registry
    if orcaRunning {
      await registry.add(FixtureSource(id: "orca"))
    }
    let native = "shared-id"
    await registry.record(HookSignal(agentSessionID: native, agent: .codex, state: .working, at: .now))
    let hook = ClaudePermissionHook(sessionID: native, cwd: nil, toolName: "Read", toolInput: .object([:]))
    let broker = host.runtime.broker
    let holding = Task { await broker.hold(hook, zmxSession: nil) }
    defer { holding.cancel() }
    let id = "hook:" + native
    try await eventually { await registry.session(id)?.state == .needsYou(reason: .permission) }
    let row = try #require(await registry.session(id))
    #expect(row.agent == "claude" && row.pendingPermission == nil && !row.capabilities.contains(.answerPermission))
    #expect(row.preview == (orcaRunning ? "Answer in Orca." : "Answer in the terminal."))
    let held = try #require(await broker.held.first)
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    for (request, decision) in [("allow", PermissionDecision.allow), ("deny", .deny(message: nil))] {
      try await client.send(.answerPermission(
        requestId: request, sessionId: id, permissionId: held.request.id, decision: decision
      ))
      #expect(try await client.receive { $0.writeResult(request) }?.code == .stalePrompt)
    }
    #expect(await broker.owns(permissionID: held.request.id))
  }
}
