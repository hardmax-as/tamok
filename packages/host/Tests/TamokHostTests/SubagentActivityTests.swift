import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// A Claude Code session whose main agent has ended its turn while subagents (the Agent tool, often in the
/// background) still run. Payload shapes captured from Claude Code 2.1.353 hooks and scrubbed
/// (Tests/Fixtures/claude-hooks/subagent-*.json, stop-*.json); the non-subagent and completed entries in
/// `stop-with-background-subagent.json` were added to exercise the filter.
@Suite(.timeLimit(.minutes(5)))
struct SubagentActivityTests {
  static let session = "5f0c2a1e-8d3b-4c7a-9e21-6b4d0f8a2c19"
  static let agent = "a7b734a742a25bd32"
  let start = Date(timeIntervalSince1970: 1_800_000_000)

  func event(_ name: String) throws -> ClaudeHookEvent {
    try ClaudeHookEvent.parse(hookFixture(name))
  }

  func event(json: String) throws -> ClaudeHookEvent {
    try ClaudeHookEvent.parse(Data(json.utf8))
  }

  // MARK: Parsing

  @Test func subagentStartAndStopCarryTheAgentIDAndNoMainState() throws {
    let started = try event("subagent-start")
    #expect(started.kind == .subagentStart)
    #expect(started.sessionID == Self.session)
    #expect(started.agentID == Self.agent)
    #expect(!started.root)
    #expect(started.state == nil, "a subagent starting says nothing new about the main agent")
    #expect(started.clears == .none)

    let stopped = try event("subagent-stop")
    #expect(stopped.kind == .subagentStop)
    #expect(stopped.agentID == Self.agent)
    #expect(stopped.state == nil)
    #expect(stopped.clears == .none, "a subagent ending must not clear the main agent's held prompts")
  }

  @Test func mainStopListsOnlyRunningBackgroundSubagents() throws {
    let stop = try event("stop-with-background-subagent")
    #expect(stop.kind == .stop && stop.root)
    #expect(stop.runningBackgroundSubagents == [Self.agent])
    #expect(try event("stop-no-background-tasks").runningBackgroundSubagents == [])
    #expect(try event("post-tool-use").runningBackgroundSubagents == nil, "older payloads have no list")
  }

  @Test func aSubagentsOwnToolCallIsMarkedWithItsAgent() throws {
    let tool = try event("subagent-pre-tool-use")
    #expect(tool.kind == .preToolUse)
    #expect(tool.agentID == Self.agent)
    #expect(!tool.root)
  }

  @Test func oversizedOrOddAgentFieldsAreCappedOrDropped() throws {
    let long = String(repeating: "a", count: 500)
    let parsed = try event(json: """
    {"session_id":"s","hook_event_name":"SubagentStart","agent_id":"\(long)"}
    """)
    #expect(parsed.agentID == nil, "an id past the cap is refused, never truncated into a different id")
    let tasks = (0 ..< 200).map { #"{"id":"a\#($0)","type":"subagent","status":"running"}"# }
    let stop = try event(json: """
    {"session_id":"s","hook_event_name":"Stop","background_tasks":[\(tasks.joined(separator: ","))]}
    """)
    #expect(stop.runningBackgroundSubagents?.count == ActiveSubagents.maxPerSession)
  }

  // MARK: Tracking

  @Test func runsFromStartToStopAcrossTheMainStop() throws {
    var tracker = ActiveSubagents()
    try tracker.apply(event("subagent-start"), at: start)
    #expect(tracker.count(for: Self.session, at: start) == 1)
    try tracker.apply(event("stop-with-background-subagent"), at: start.addingTimeInterval(1))
    #expect(tracker.count(for: Self.session, at: start.addingTimeInterval(2)) == 1, "still running after main Stop")
    try tracker.apply(event("subagent-stop"), at: start.addingTimeInterval(30))
    #expect(tracker.count(for: Self.session, at: start.addingTimeInterval(30)) == 0)
  }

  @Test func theMainStopSnapshotIsEnoughWithoutSubagentHooks() throws {
    // Hooks installed before SubagentStart/SubagentStop existed still deliver Stop with its background tasks.
    var tracker = ActiveSubagents()
    try tracker.apply(event("stop-with-background-subagent"), at: start)
    #expect(tracker.count(for: Self.session, at: start) == 1)
    try tracker.apply(event("stop-no-background-tasks"), at: start.addingTimeInterval(60))
    #expect(tracker.count(for: Self.session, at: start.addingTimeInterval(60)) == 0)
  }

  @Test func aLostSubagentStopExpiresAfterTheSilenceLimit() throws {
    var tracker = ActiveSubagents()
    try tracker.apply(event("subagent-start"), at: start)
    // Its own tool calls keep it alive.
    let later = start.addingTimeInterval(ActiveSubagents.silenceLimit - 10)
    try tracker.apply(event("subagent-pre-tool-use"), at: later)
    #expect(tracker.count(for: Self.session, at: later.addingTimeInterval(ActiveSubagents.silenceLimit - 1)) == 1)
    #expect(tracker.count(for: Self.session, at: later.addingTimeInterval(ActiveSubagents.silenceLimit + 1)) == 0)
    tracker.expire(at: later.addingTimeInterval(ActiveSubagents.silenceLimit + 1))
    #expect(tracker.isEmpty)
  }

  @Test func sessionEndAndANewPromptClearTheSession() throws {
    var tracker = ActiveSubagents()
    try tracker.apply(event("subagent-start"), at: start)
    try tracker.apply(event(json: #"{"session_id":"\#(Self.session)","hook_event_name":"SessionEnd"}"#), at: start)
    #expect(tracker.count(for: Self.session, at: start) == 0)

    try tracker.apply(event("subagent-start"), at: start)
    try tracker.apply(
      event(json: #"{"session_id":"\#(Self.session)","hook_event_name":"UserPromptSubmit"}"#), at: start
    )
    #expect(tracker.count(for: Self.session, at: start) == 0)
    // A background subagent that is in fact still running shows itself again with its next tool call.
    try tracker.apply(event("subagent-pre-tool-use"), at: start.addingTimeInterval(5))
    #expect(tracker.count(for: Self.session, at: start.addingTimeInterval(5)) == 1)
  }

  @Test func aLateToolCallOrStaleSnapshotNeverRevivesAStoppedSubagent() throws {
    var tracker = ActiveSubagents()
    try tracker.apply(event("subagent-start"), at: start)
    try tracker.apply(event("subagent-stop"), at: start.addingTimeInterval(10))
    // Separate hook processes can arrive out of order.
    try tracker.apply(event("subagent-pre-tool-use"), at: start.addingTimeInterval(11))
    try tracker.apply(event("stop-with-background-subagent"), at: start.addingTimeInterval(12))
    #expect(tracker.count(for: Self.session, at: start.addingTimeInterval(12)) == 0)
  }

  @Test func aSubagentsOwnFailureStopsIt() throws {
    var tracker = ActiveSubagents()
    try tracker.apply(event("subagent-start"), at: start)
    try tracker.apply(event(json: """
    {"session_id":"\(Self.session)","hook_event_name":"StopFailure","agent_id":"\(Self.agent)"}
    """), at: start.addingTimeInterval(5))
    #expect(tracker.count(for: Self.session, at: start.addingTimeInterval(5)) == 0)
    // The main agent's failure leaves its subagents alone.
    try tracker.apply(event("subagent-start"), at: start)
    try tracker.apply(event(json: #"{"session_id":"\#(Self.session)","hook_event_name":"StopFailure"}"#), at: start)
    #expect(tracker.count(for: Self.session, at: start) == 0, "the id stopped above stays stopped")
    try tracker.apply(event(json: """
    {"session_id":"\(Self.session)","hook_event_name":"SubagentStart","agent_id":"a99"}
    """), at: start)
    try tracker.apply(event(json: #"{"session_id":"\#(Self.session)","hook_event_name":"StopFailure"}"#), at: start)
    #expect(tracker.count(for: Self.session, at: start) == 1)
  }

  @Test func sessionsAreTrackedApartAndCapped() throws {
    var tracker = ActiveSubagents()
    for index in 0 ..< ActiveSubagents.maxPerSession + 20 {
      try tracker.apply(event(json: """
      {"session_id":"one","hook_event_name":"SubagentStart","agent_id":"a\(index)"}
      """), at: start)
    }
    try tracker.apply(event("subagent-start"), at: start)
    #expect(tracker.count(for: "one", at: start) == ActiveSubagents.maxPerSession)
    #expect(tracker.count(for: Self.session, at: start) == 1)
  }

  // MARK: Registry

  /// The main agent's Stop leaves the row idle (its state is not touched), and the row carries the count until the
  /// last subagent stops.
  @Test func registryCarriesTheCountOnTheSessionRow() async throws {
    let registry = SessionRegistry()
    let id = "hook:" + Self.session
    // As `HostServer.eventHook` does: one republish per event.
    func deliver(_ name: String, at date: Date) async throws {
      let event = try event(name)
      let changed = await registry.noteSubagents(event, at: date)
      if let state = event.state {
        await registry.record(HookSignal(
          agentSessionID: event.sessionID, cwd: event.cwd, state: state, at: date, activity: event.activity
        ))
      } else if changed {
        await registry.recompute()
      }
    }
    let now = Date()
    try await deliver("subagent-start", at: now)
    try await deliver("stop-with-background-subagent", at: now)
    let waiting = try #require(await registry.session(id))
    #expect(waiting.state == .idle)
    #expect(waiting.activeSubagentCount == 1)

    try await deliver("subagent-stop", at: now)
    let finished = try #require(await registry.session(id))
    #expect(finished.state == .idle)
    #expect(finished.activeSubagentCount == nil)
  }

  /// Two tabs resumed into the same conversation: only the row the hooks matched carries the count.
  @Test func anIdleDuplicateOfTheConversationDoesNotBorrowTheCount() async throws {
    func row(_ id: String, _ state: SessionState) -> SessionSummary {
      SessionSummary(
        id: id, title: id, agent: "claude", agentSessionID: Self.session, source: "fixture",
        cwd: "/Users/example/dev/project", state: state, statusSource: .heuristic, updatedAt: Date()
      )
    }
    let source = FixtureSource(id: "fixture", sessions: [row("active", .working), row("idle", .idle)])
    let registry = SessionRegistry(refreshInterval: .seconds(60))
    await registry.register(source)
    await registry.start()
    defer { Task { await registry.stop() } }
    let now = Date()
    _ = try await registry.noteSubagents(event("subagent-start"), at: now)
    await registry.record(HookSignal(agentSessionID: Self.session, state: .working, at: now.addingTimeInterval(1)))
    let counts = await [registry.session("fixture:active"), registry.session("fixture:idle")].map {
      $0?.activeSubagentCount
    }
    #expect(counts.compactMap(\.self) == [1], "exactly one row carries the count: \(counts)")
    #expect(await registry.session("fixture:idle")?.activeSubagentCount == nil)
  }

  @Test func claudeHooksIncludeTheSubagentEvents() {
    #expect(ClaudeHookInstaller.eventHooks.contains("SubagentStart"))
    #expect(ClaudeHookInstaller.eventHooks.contains("SubagentStop"))
    let request = HookForwarder.request(
      agent: "claude", arguments: ["SubagentStop", "--socket", "/tmp/tamok.sock"], stdin: Data("{}".utf8),
      environment: [:]
    )
    #expect(request?.path == "/hooks/claude/event")
    #expect(request?.timeout == 4)
  }
}
