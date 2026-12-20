import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(1)))
struct SessionModelWriteTests {
  @Test func modelSwitchIsSessionScopedAndAudited() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()
    try await client.sendRaw(
      #"""
      {"setModel":{"requestId":"model-1","sessionId":"fixture:docs",
      "change":{"field":"model","value":"gpt-6-sol","interrupt":false}}}
      """#
    )
    #expect(try await client.receive { $0.writeResult("model-1") } == .some(nil))
    #expect(await host.fixture.recordedWrites == [.text(sessionID: "docs", text: "/model gpt-6-sol")])
    #expect(await host.runtime.audit.outcomes().map(\.result) == ["ok"])
  }

  @Test func effortIsAnotherAuditedTapAndDuplicateRequestsDoNotTypeTwice() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (client, _) = try await connected(host)
    defer { client.close() }
    for _ in 0 ..< 2 {
      try await client.send(.setModel(
        requestId: "effort-1",
        sessionId: "fixture:docs",
        change: ModelChange(field: .effort, value: "low")
      ))
      #expect(try await client.receive { $0.writeResult("effort-1") } == .some(nil))
    }
    #expect(await host.fixture.recordedWrites == [.text(sessionID: "docs", text: "/model --reasoning=low")])
    #expect(await host.runtime.audit.outcomes().map(\.kind) == [.setModel])
    #expect(await host.runtime.registry.session("fixture:docs")?.model?.effort == "low")
  }

  @Test func workingRefusesUntilAnExplicitInterruptAndStillRefusesOnTimeout() async throws {
    let host = try await TestHost.start(interruptWait: .milliseconds(150))
    defer { Task { await host.stop() } }
    try await host.fixture.setState(.working, preview: nil, sessionID: "docs")
    let (client, _) = try await connected(host)
    defer { client.close() }
    try await client.send(.setModel(
      requestId: "busy",
      sessionId: "fixture:docs",
      change: ModelChange(field: .model, value: "gpt-6-sol")
    ))
    #expect(try await client.receive { $0.writeResult("busy") }?.code == .refused)
    #expect(await host.fixture.recordedWrites.isEmpty)
    await host.fixture.setInterruptBehaviour(.never)
    try await client.send(.setModel(
      requestId: "timeout",
      sessionId: "fixture:docs",
      change: ModelChange(field: .model, value: "gpt-6-sol", interrupt: true)
    ))
    #expect(try await client.receive { $0.writeResult("timeout") }?.code == .refused)
    #expect(await host.fixture.recordedWrites == [.key(sessionID: "docs", key: .escape)])
    await host.fixture.setInterruptBehaviour(.immediate)
    try await client.send(.setModel(
      requestId: "interrupt",
      sessionId: "fixture:docs",
      change: ModelChange(field: .model, value: "gpt-6-sol", interrupt: true)
    ))
    #expect(try await client.receive { $0.writeResult("interrupt") } == .some(nil))
    #expect(await host.fixture.recordedWrites.last == .text(sessionID: "docs", text: "/model gpt-6-sol"))
    #expect(await host.runtime.audit.outcomes().map(\.kind) == [
      .setModel,
      .interrupt,
      .setModel,
      .interrupt,
      .setModel,
    ])
  }

  @Test(arguments: [ModelChange.Field.model, .effort])
  func permissionInFreshDiscoveryRefusesBeforeInterruptDespiteMergedWorkingState(_ field: ModelChange
    .Field) async throws
  {
    let host = try await TestHost.start(interruptWait: .milliseconds(150))
    defer { Task { await host.stop() } }
    let registry = host.runtime.registry
    var session = try #require(try await host.fixture.discover().first { $0.id == "docs" })
    session.state = .needsYou(reason: .permission)
    session.statusSource = .heuristic
    session.pendingPermission = PermissionRequest(
      id: "model-permission", kind: .toolUse, tool: ScreenDialog.toolName, summary: "Run tests",
      detail: "swift test", askedAt: session.updatedAt
    )
    await host.fixture.add(session)
    await registry.refreshSource(of: "fixture:docs")
    let nativeID = try #require(session.agentSessionID)
    await registry.record(HookSignal(agentSessionID: nativeID, agent: .codex, state: .working, at: Date()))
    // The newer hook clears the merged prompt, but fresh discovery still reports it.
    #expect(await registry.session("fixture:docs")?.state == .working)
    #expect(await registry.session("fixture:docs")?.pendingPermission == nil)
    #expect(try await registry.modelSession("fixture:docs").pendingPermission?.id == "model-permission")
    let (client, _) = try await connected(host)
    defer { client.close() }
    try await client.send(.setModel(
      requestId: "permission-before-interrupt", sessionId: "fixture:docs",
      change: ModelChange(field: field, value: field == .model ? "gpt-6-sol" : "low", interrupt: true)
    ))
    #expect(try await client.receive { $0.writeResult("permission-before-interrupt") }?.code == .refused)
    #expect(await host.fixture.recordedWrites.isEmpty, "A pending permission forbids Escape as well as text")
    #expect(await host.fixture.recordedInput.flatMap(\.terminal).isEmpty)
    #expect(await host.runtime.audit.outcomes().map(\.kind) == [.setModel])
    #expect(await host.runtime.audit.outcomes().map(\.result) == ["refused"])
  }

  @Test func claudeRefusesWhileWorkingEvenWithInterruptAndSwitchesWhenIdle() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (client, _) = try await connected(host)
    defer { client.close() }
    // fixture:auth starts working -> .switchModel must not be advertised and setModel must refuse before Escape.
    #expect(await host.runtime.registry.session("fixture:auth")?.capabilities.contains(.switchModel) == false)
    try await client.send(.setModel(
      requestId: "claude-busy",
      sessionId: "fixture:auth",
      change: ModelChange(field: .model, value: "sonnet", interrupt: true)
    ))
    #expect(try await client.receive { $0.writeResult("claude-busy") }?.code == .refused)
    try await client.send(.setModel(
      requestId: "injection",
      sessionId: "fixture:docs",
      change: ModelChange(field: .model, value: "a\nexit")
    ))
    #expect(try await client.receive { $0.writeResult("injection") }?.code == .refused)
    #expect(await host.fixture.recordedWrites.isEmpty)

    // Once idle, .switchModel is advertised and both model and effort switches dispatch and audit cleanly.
    try await host.fixture.setState(.idle, preview: nil, sessionID: "auth")
    await host.runtime.registry.refreshSource(of: "fixture:auth")
    #expect(await host.runtime.registry.session("fixture:auth")?.capabilities.contains(.switchModel) == true)
    try await client.send(.setModel(
      requestId: "claude-model",
      sessionId: "fixture:auth",
      change: ModelChange(field: .model, value: "sonnet")
    ))
    #expect(try await client.receive { $0.writeResult("claude-model") } == .some(nil))
    try await client.send(.setModel(
      requestId: "claude-effort",
      sessionId: "fixture:auth",
      change: ModelChange(field: .effort, value: "low")
    ))
    #expect(try await client.receive { $0.writeResult("claude-effort") } == .some(nil))
    #expect(await host.fixture.recordedWrites == [
      .text(sessionID: "auth", text: "/model sonnet"),
      .text(sessionID: "auth", text: "/effort low"),
    ])
    #expect(await host.runtime.registry.session("fixture:auth")?.model?.name == "sonnet")
    #expect(await host.runtime.registry.session("fixture:auth")?.model?.effort == "low")
    #expect(await host.runtime.audit.outcomes().map(\.result) == ["refused", "refused", "ok", "ok"])
  }

  @Test func pendingSwitchSurvivesConnectionsAndStaleScreenCannotUnlockIt() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let registry = host.runtime.registry
    let old = "• Model changed to gpt-6-sol high for this session only"
    let change = ModelChange(field: .model, value: "gpt-6-sol")
    await registry.markModelSent("fixture:docs", change: change, baseline: ModelScreen.confirmations(old))
    #expect(await registry.confirmModelScreen("fixture:docs", vt: old) == false)
    let (client, _) = try await connected(host)
    defer { client.close() }
    try await client.send(.setModel(
      requestId: "pending",
      sessionId: "fixture:docs",
      change: ModelChange(field: .effort, value: "low")
    ))
    #expect(try await client.receive { $0.writeResult("pending") }?.code == .refused)
    #expect(await host.fixture.recordedWrites.isEmpty)
    #expect(await registry.confirmModelScreen(
      "fixture:docs",
      vt: "• Model changed to gpt-6-sol medium for this session only"
    ))
    #expect(await registry.session("fixture:docs")?.model?.name == "gpt-6-sol")
    #expect(await registry.session("fixture:docs")?.model?.pendingChange == nil)
  }

  @Test(arguments: [SessionState.unknown, .failed, .done, .needsYou(reason: .permission), .needsYou(reason: .question)])
  func refusesStatesThatAreNotAnInputPrompt(_ state: SessionState) async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    try await host.fixture.setState(state, preview: nil, sessionID: "docs")
    let (client, _) = try await connected(host)
    defer { client.close() }
    try await client.send(.setModel(
      requestId: "state",
      sessionId: "fixture:docs",
      change: ModelChange(field: .model, value: "gpt-6-sol")
    ))
    #expect(try await client.receive { $0.writeResult("state") }?.code == .refused)
    #expect(await host.fixture.recordedWrites.isEmpty)
  }

  @Test func anOldRecordWithAFutureTimestampCannotConfirmASwitch() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    var session = try #require(try await host.fixture.discover().first { $0.id == "docs" })
    session.model = SessionModel(name: "gpt-6-sol", effort: "high", observedAt: Date().addingTimeInterval(3600))
    await host.fixture.add(session)
    await host.runtime.registry.refreshSource(of: "fixture:docs")
    await host.runtime.registry.markModelSent(
      "fixture:docs",
      change: ModelChange(field: .model, value: "gpt-6-sol"),
      baseline: []
    )
    #expect(await host.runtime.registry.session("fixture:docs")?.model?.pendingChange != nil)
  }

  @Test(arguments: [false, true], ["claude", "codex"])
  func settingsDoNotCarryIntoAReplacementAgent(confirmed: Bool, agent: String) async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let registry = host.runtime.registry
    var original = try #require(try await host.fixture.discover().first { $0.id == "docs" })
    original.agentSessionID = "original-thread"
    await host.fixture.add(original)
    await registry.refreshSource(of: "fixture:docs")
    await registry.markModelSent(
      "fixture:docs",
      change: ModelChange(field: .model, value: "gpt-6-sol"),
      baseline: []
    )
    if confirmed {
      #expect(await registry.confirmModelScreen(
        "fixture:docs",
        vt: "Model changed to gpt-6-sol high for this session only"
      ))
    }
    var replacement = try #require(try await host.fixture.discover().first { $0.id == "docs" })
    replacement.agent = agent
    replacement.agentSessionID = "replacement-thread"
    replacement.model = nil
    await host.fixture.add(replacement)
    await registry.refreshSource(of: "fixture:docs")
    #expect(await registry.session("fixture:docs")?.model == nil)
    try await registry.beginModelSwitch("fixture:docs")
    await registry.endModelSwitch("fixture:docs")
  }

  private func connected(_ host: TestHost) async throws -> (WSClient, PairResponse) {
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()
    return (client, device)
  }
}
