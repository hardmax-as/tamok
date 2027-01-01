import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

/// "Switch when this turn ends" (`ClientFrame.scheduleModelSwitch`): the host keeps the plan and types it only when
/// the same agent and conversation are idle with an empty input line, and drops it otherwise.
@Suite(.timeLimit(.minutes(2)))
struct ModelScheduleTests {
  @Test func aKeptSwitchWaitsForTheTurnThenTypesModelThenEffortAsTheDevice() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let registry = host.runtime.registry
    let (client, device) = try await connected(host)
    defer { client.close() }
    let auth = try #require(await registry.session("fixture:auth"))
    #expect(auth.state == .working)
    #expect(auth.capabilities.contains(.scheduleModelSwitch))
    #expect(!auth.capabilities.contains(.switchModel))

    try await client.send(.scheduleModelSwitch(
      requestId: "keep", sessionId: "fixture:auth", plan: ModelSwitchPlan(model: "sonnet", effort: "low")
    ))
    #expect(try await client.receive { $0.writeResult("keep") } == .some(nil))
    #expect(await registry.session("fixture:auth")?.model?.scheduled?.status == .waiting)
    #expect(await registry.session("fixture:auth")?.model?.scheduled?.plan.summary == "sonnet · low")
    await registry.refreshSource(of: "fixture:auth")
    #expect(await host.fixture.recordedWrites.isEmpty, "Nothing is typed while the agent works")

    try await host.fixture.setState(.idle, preview: nil, sessionID: "auth")
    await registry.refreshSource(of: "fixture:auth")
    let outcome = try await waitForOutcome(registry, "fixture:auth")
    #expect(outcome.status == .applied)
    #expect(await host.fixture.recordedWrites == [
      .text(sessionID: "auth", text: "/model sonnet"), .text(sessionID: "auth", text: "/effort low"),
    ])
    let audit = await host.runtime.audit.outcomes()
    #expect(audit.map(\.kind) == [.scheduleModelSwitch, .setModel, .setModel])
    #expect(audit.filter { $0.kind == .setModel }.map(\.detail) == ["model after turn", "effort after turn"])
    #expect(audit.allSatisfy { $0.deviceId == device.deviceId && $0.result == "ok" })
    #expect(await registry.session("fixture:auth")?.model?.effort == "low")

    // Dismissing the outcome clears it.
    try await client.send(.cancelModelSwitch(requestId: "dismiss", sessionId: "fixture:auth"))
    #expect(try await client.receive { $0.writeResult("dismiss") } == .some(nil))
    #expect(await registry.session("fixture:auth")?.model?.scheduled == nil)
  }

  @Test func aNewConversationDropsTheSwitchWithoutTyping() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let registry = host.runtime.registry
    let (client, _) = try await connected(host)
    defer { client.close() }
    try await client.send(.scheduleModelSwitch(
      requestId: "keep", sessionId: "fixture:auth", plan: ModelSwitchPlan(model: "haiku")
    ))
    #expect(try await client.receive { $0.writeResult("keep") } == .some(nil))
    var replaced = try #require(try await host.fixture.discover().first { $0.id == "auth" })
    replaced.agentSessionID = "30000000-0000-4000-8000-000000000009"
    replaced.state = .idle
    await host.fixture.add(replaced)
    await registry.refreshSource(of: "fixture:auth")
    let outcome = try await waitForOutcome(registry, "fixture:auth")
    #expect(outcome.status == .dropped)
    #expect(outcome.message?.contains("conversation") == true)
    #expect(await host.fixture.recordedWrites.isEmpty)
  }

  @Test func aDraftOnTheInputLineWhenTheTurnEndsDropsTheSwitch() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let registry = host.runtime.registry
    let (client, _) = try await connected(host)
    defer { client.close() }
    try await client.send(.scheduleModelSwitch(
      requestId: "keep", sessionId: "fixture:auth", plan: ModelSwitchPlan(model: "sonnet", effort: "low")
    ))
    #expect(try await client.receive { $0.writeResult("keep") } == .some(nil))
    var idle = try #require(try await host.fixture.discover().first { $0.id == "auth" })
    idle.state = .idle
    try await host.fixture.add(idle, screen: Fixture.text("real/screens/claude-input-named-draft.txt"))
    await registry.refreshSource(of: "fixture:auth")
    let outcome = try await waitForOutcome(registry, "fixture:auth")
    #expect(outcome.status == .dropped)
    #expect(outcome.message?.contains("input line has text") == true)
    #expect(outcome.message?.contains("Nothing was switched") == true)
    #expect(await host.fixture.recordedWrites.isEmpty)
  }

  /// The state says idle a moment before the screen stops drawing the turn: the switch waits, it is not dropped.
  @Test func aScreenStillShowingTheTurnPutsTheSwitchBackToWaiting() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let registry = host.runtime.registry
    let (client, _) = try await connected(host)
    defer { client.close() }
    try await client.send(.scheduleModelSwitch(
      requestId: "keep", sessionId: "fixture:auth", plan: ModelSwitchPlan(model: "sonnet")
    ))
    #expect(try await client.receive { $0.writeResult("keep") } == .some(nil))
    var idle = try #require(try await host.fixture.discover().first { $0.id == "auth" })
    idle.state = .idle
    try await host.fixture.add(idle, screen: Fixture.text("real/screens/claude-working.txt"))
    await registry.refreshSource(of: "fixture:auth")
    try await Task.sleep(for: .milliseconds(600))
    await registry.refreshSource(of: "fixture:auth")
    #expect(await registry.session("fixture:auth")?.model?.scheduled?.status == .waiting)
    #expect(await host.fixture.recordedWrites.isEmpty)
    #expect(await host.runtime.audit.outcomes().map(\.kind) == [.scheduleModelSwitch], "A retry leaves no entries")

    await host.fixture.add(idle)
    let outcome = try await waitForOutcome(registry, "fixture:auth")
    #expect(outcome.status == .applied)
    #expect(await host.fixture.recordedWrites == [.text(sessionID: "auth", text: "/model sonnet")])
  }

  @Test func geminiIsNotKeptBecauseItsInputLineCannotBeChecked() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let gemini = SessionSummary(
      id: "gem", title: "Gemini", agent: "gemini", source: "fixture", cwd: "/Users/demo/dev/app",
      state: .working, statusSource: .stateFile, updatedAt: Date(), capabilities: FixtureSource.allCapabilities
    )
    await host.fixture.add(gemini)
    await host.runtime.registry.refresh(sourceID: "fixture")
    #expect(await host.runtime.registry.session("fixture:gem")?.capabilities.contains(.scheduleModelSwitch) == false)
    await #expect(throws: WireError.self) {
      try await host.runtime.registry.scheduleModelSwitch(
        "fixture:gem", plan: ModelSwitchPlan(effort: "low"), deviceId: "dev-1"
      )
    }
  }

  /// While a kept plan is typed, no tap lands between its model and effort commands, and a missed discovery does not
  /// forget it.
  @Test func aKeptSwitchBeingTypedHoldsTheSession() async throws {
    let source = FixtureSource(id: "fixture")
    let item = FixtureDemo.auth(source: "fixture", now: Date())
    await source.add(item.session, transcript: item.transcript)
    let registry = SessionRegistry(refreshInterval: .seconds(60))
    await registry.register(source)
    await registry.start()
    defer { Task { await registry.stop() } }
    try await registry.scheduleModelSwitch("fixture:auth", plan: ModelSwitchPlan(model: "opus"), deviceId: "dev-1")
    await registry.holdScheduleForTest("fixture:auth")
    await #expect(throws: WireError.self) { try await registry.beginModelSwitch("fixture:auth") }
    await #expect(throws: Never.self) { try await registry.beginModelSwitch("fixture:auth", forSchedule: true) }
    await registry.endModelSwitch("fixture:auth")
    var rows: [String: SessionSummary] = [:]
    await registry.decorateSchedulesForTest(&rows)
    #expect(await registry.modelSchedules.entries["fixture:auth"]?.switchState.status == .applying)
  }

  @Test func cancellingBeforeTheTurnEndsTypesNothing() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let registry = host.runtime.registry
    let (client, _) = try await connected(host)
    defer { client.close() }
    try await client.send(.scheduleModelSwitch(
      requestId: "keep", sessionId: "fixture:auth", plan: ModelSwitchPlan(effort: "max")
    ))
    #expect(try await client.receive { $0.writeResult("keep") } == .some(nil))
    try await client.send(.cancelModelSwitch(requestId: "cancel", sessionId: "fixture:auth"))
    #expect(try await client.receive { $0.writeResult("cancel") } == .some(nil))
    #expect(await registry.session("fixture:auth")?.model?.scheduled == nil)
    try await host.fixture.setState(.idle, preview: nil, sessionID: "auth")
    await registry.refreshSource(of: "fixture:auth")
    try await Task.sleep(for: .milliseconds(300))
    #expect(await host.fixture.recordedWrites.isEmpty)
    #expect(await host.runtime.audit.outcomes().map(\.kind) == [.scheduleModelSwitch, .cancelModelSwitch])
  }

  @Test func refusesInvalidPlansAndUnsupportedSessions() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (client, _) = try await connected(host)
    defer { client.close() }
    for (id, plan) in [("empty", ModelSwitchPlan()), ("bad", ModelSwitchPlan(effort: "turbo"))] {
      try await client.send(.scheduleModelSwitch(requestId: id, sessionId: "fixture:auth", plan: plan))
      #expect(try await client.receive { $0.writeResult(id) }?.code == .refused)
    }
    #expect(await host.runtime.registry.session("fixture:auth")?.model?.scheduled == nil)
  }

  /// After `ScheduledModelSwitch.lifetime` a waiting switch is dropped, with its outcome shown for a while.
  @Test func aSwitchExpiresAfterFifteenMinutes() async throws {
    let clock = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
    let source = FixtureSource(id: "fixture")
    let item = FixtureDemo.auth(source: "fixture", now: clock.withLock { $0 })
    await source.add(item.session, transcript: item.transcript)
    let registry = SessionRegistry(refreshInterval: .seconds(60), now: { clock.withLock { $0 } })
    await registry.register(source)
    await registry.start()
    defer { Task { await registry.stop() } }
    try await registry.scheduleModelSwitch("fixture:auth", plan: ModelSwitchPlan(model: "opus"), deviceId: "dev-1")
    #expect(await registry.session("fixture:auth")?.model?.scheduled?.status == .waiting)
    clock.withLock { $0 = $0.addingTimeInterval(ScheduledModelSwitch.lifetime + 1) }
    await registry.refresh(sourceID: "fixture")
    let expired = await registry.session("fixture:auth")?.model?.scheduled
    #expect(expired?.status == .dropped)
    #expect(expired?.message?.contains("15 minutes") == true)
    clock.withLock { $0 = $0.addingTimeInterval(SessionRegistry.modelScheduleOutcomeLifetime + 1) }
    await registry.refresh(sourceID: "fixture")
    #expect(await registry.session("fixture:auth")?.model?.scheduled == nil)
  }

  private func waitForOutcome(_ registry: SessionRegistry, _ id: String) async throws -> ScheduledModelSwitch {
    let deadline = ContinuousClock.now + .seconds(10)
    while ContinuousClock.now < deadline {
      if let scheduled = await registry.session(id)?.model?.scheduled, !scheduled.isOpen {
        return scheduled
      }
      try await Task.sleep(for: .milliseconds(50))
      await registry.refreshSource(of: id)
    }
    throw WireError(code: .refused, message: "No outcome")
  }

  private func connected(_ host: TestHost) async throws -> (WSClient, PairResponse) {
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()
    return (client, device)
  }
}

extension SessionRegistry {
  func holdScheduleForTest(_ id: String) {
    modelSchedules.entries[id]?.switchState.status = .applying
  }

  func decorateSchedulesForTest(_ rows: inout [String: SessionSummary]) {
    decorateModelSchedules(&rows)
  }
}
