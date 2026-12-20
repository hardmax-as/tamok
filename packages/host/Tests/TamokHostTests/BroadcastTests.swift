import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct BroadcastTests {
  @Test func terminalErrorAndNextTurnUseStructuredEvents() throws {
    let lines = try Fixture.text("synthetic/codex/failed-turn-0.169.0.jsonl").split(separator: "\n")
    func state(_ records: [Substring]) -> SessionState {
      CodexParsers.turnStatus(Data(records.joined(separator: "\n").utf8)).state
    }
    #expect(state(Array(lines.prefix(2))) == .working)
    #expect(state(Array(lines)) == .failed)
    #expect(state(Array(lines) + [lines[0]]) == .working)
    let newer = lines[0].replacingOccurrences(of: "task_started", with: "turn_started")
      .replacingOccurrences(of: "fixture-turn", with: "later-turn")
    #expect(state([lines[0], Substring(newer), lines[2]]) == .working)
  }

  @Test func replacementWorkingStateAndDialogSkipBeforeAnyBytes() async throws {
    let source = FixtureSource()
    await source.seedDemo()
    let registry = SessionRegistry()
    await registry.register(source)
    await registry.refreshAll()
    let id = "fixture:docs"
    let baseline = try #require(await registry.session(id)?.broadcastRevision)
    try await source.setState(.working, preview: nil, sessionID: "docs")
    await #expect(throws: BroadcastOffer.changed) { try await registry.broadcast(
      "Continue",
      sessionID: id,
      revision: baseline
    ) }
    try await source.setState(.idle, preview: nil, sessionID: "docs")
    await #expect(throws: BroadcastOffer.changed) { try await registry.broadcast(
      "Continue",
      sessionID: id,
      revision: baseline
    ) }
    var row = try #require(try await source.discover().first { $0.id == "docs" })
    row.agentSessionID = UUID().uuidString
    await source.add(row)
    await registry.refreshAll()
    let replacement = try #require(await registry.session(id)?.broadcastRevision)
    #expect(replacement != baseline)
    try await source.add(row, screen: Fixture.text("synthetic/screens/codex-approval.txt"))
    await #expect(throws: BroadcastOffer.changed) { try await registry.broadcast(
      "Continue",
      sessionID: id,
      revision: replacement
    ) }
    await registry.refreshAll()
    #expect(await registry.session(id)?.broadcastRevision == nil)
    await registry.remove(sourceID: source.id)
    await #expect(throws: BroadcastOffer.changed) { try await registry.broadcast(
      "Continue",
      sessionID: id,
      revision: replacement
    ) }
    #expect(await source.recordedWrites.isEmpty)
  }

  @Test func unreportedLocalEditAfterReviewPreservesWholeDraft() async throws {
    let source = FixtureSource()
    await source.seedDemo()
    let registry = SessionRegistry()
    await registry.register(source)
    await registry.refreshAll()
    let id = "fixture:docs"
    let revision = try #require(await registry.session(id)?.broadcastRevision)
    await source.typeOnMac("my unfinished question", sessionID: "docs")
    await #expect(throws: BroadcastOffer.changed) {
      try await registry.broadcast("Continue", sessionID: id, revision: revision)
    }
    #expect(await source.recordedWrites.isEmpty)
    #expect(await source.inputLine(sessionID: "docs") == "my unfinished question")
  }

  @Test func rawTerminalWriteCannotBeReachedThroughBroadcast() async throws {
    let world = try await KittyConformance.running(screen: "")
    defer { world.cleanup() }
    let registry = SessionRegistry()
    await registry.register(world.source)
    await registry.refreshAll()
    let rows = await registry.sessions
    #expect(!rows.isEmpty)
    #expect(rows.allSatisfy { $0.broadcastRevision == nil })
    for row in rows {
      await #expect(throws: BroadcastOffer.changed) {
        try await registry.broadcast("Continue", sessionID: row.id, revision: UUID())
      }
    }
    #expect(world.received().isEmpty)
  }

  @Test func shellAndUnknownAgentsCannotOfferOrReceiveMessages() async throws {
    let source = FixtureSource()
    let registry = SessionRegistry()
    await registry.register(source)
    for agent in ["shell", "terminal", "unknown"] {
      var row = FixtureDemo.docs(source: source.id, now: Date()).session
      row.agent = agent
      row.statusSource = .programStatus
      row.broadcastRevision = UUID()
      await source.add(row)
      await registry.refreshAll()
      #expect(await registry.session("fixture:docs")?.broadcastRevision == nil)
      await #expect(throws: BroadcastOffer.changed) {
        try await registry.broadcast("Continue", sessionID: "fixture:docs", revision: UUID())
      }
    }
    #expect(await source.recordedWrites.isEmpty)
  }

  @Test func pairedHostsDeliverOnceAndSkipAChangedRecipientWithTheSameID() async throws {
    let ready = try await TestHost.start()
    defer { Task { await ready.stop() } }
    let changed = try await TestHost.start()
    defer { Task { await changed.stop() } }
    let (first, readyRequest) = try await reviewDocs(on: ready)
    defer { first.close() }
    let (second, staleRequest) = try await reviewDocs(on: changed)
    defer { second.close() }
    #expect(await ready.fixture.recordedWrites.isEmpty)
    #expect(await changed.fixture.recordedWrites.isEmpty)
    try await changed.fixture.setState(.working, preview: nil, sessionID: "docs")

    for _ in 0 ..< 2 {
      try await first.send(readyRequest)
      #expect(try await first.receive { $0.writeResult("broadcast") } == .some(nil))
    }
    try await second.send(staleRequest)
    #expect(try await second.receive { $0.writeResult("broadcast") }?.noSessionInput == true)
    #expect(await ready.fixture.recordedWrites == [.text(sessionID: "docs", text: "Status?")])
    #expect(await changed.fixture.recordedWrites.isEmpty)
    #expect(await ready.runtime.audit.outcomes().map(\.result) == ["ok"])
    #expect(await changed.runtime.audit.outcomes().map(\.result) == ["refused"])
  }

  @Test func backgroundSendRequiresOriginalPromptAndReceiptLookupNeverWrites() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (client, offer) = try await reviewDocs(on: host)
    defer { client.close() }
    guard case let .broadcastText(_, session, revision, text) = offer else {
      Issue.record("Missing offer")
      return
    }
    try await client.send(.sendToPrompt(requestId: "first", sessionId: session, revision: revision, text: text))
    let delivery: WireError? = try await client.receive { $0.writeResult("first") }
    #expect(delivery == nil)
    try await client.send(.readSendReceipt(requestId: "check", originalId: "first"))
    let receipt: WireError? = try await client.receive { $0.writeResult("check") }
    #expect(receipt == nil)
    try await client.send(.readSendReceipt(requestId: "lost", originalId: "unknown"))
    let missing = try await client.receive { $0.writeResult("lost") }
    #expect(missing?.code == .adapterFailed && missing?.noSessionInput != true)
    try await host.fixture.setState(.working, preview: nil, sessionID: "docs")
    try await client.send(.sendToPrompt(requestId: "old", sessionId: session, revision: revision, text: text))
    let refusal = try await client.receive { $0.writeResult("old") }
    #expect(refusal?.code == .stalePrompt && refusal?.noSessionInput == true)
    try await client.send(.readSendReceipt(requestId: "check-old", originalId: "old"))
    #expect(try await client.receive { $0.writeResult("check-old") } == refusal)
    #expect(await host.fixture.recordedWrites == [.text(sessionID: "docs", text: text)])
  }

  private func reviewDocs(on host: TestHost) async throws -> (WSClient, ClientFrame) {
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    try await client.hello(deviceId: device.deviceId)
    let rows = try await client.receive { frame -> [SessionSummary]? in
      if case let .snapshot(_, sessions) = frame {
        return sessions
      }
      return nil
    }
    let revision = try #require(rows.first { $0.id == "fixture:docs" }?.broadcastRevision)
    return (client, .broadcastText(
      requestId: "broadcast",
      sessionId: "fixture:docs",
      revision: revision,
      text: "Status?"
    ))
  }

  @Test func heldPermissionInvalidatesReview() async throws {
    let broker = PermissionBroker(timeout: .seconds(10))
    let registry = SessionRegistry(broker: broker)
    let source = FixtureSource()
    var session = FixtureDemo.docs(source: source.id, now: Date()).session
    session.agent = "claude"
    session.agentSessionID = UUID().uuidString
    await source.add(session)
    await registry.register(source)
    await registry.start()
    defer { Task { await registry.stop() } }
    let original = try #require(await registry.session("fixture:docs")?.broadcastRevision)
    let hook = try ClaudePermissionHook(
      sessionID: #require(session.agentSessionID),
      cwd: session.cwd,
      toolName: "Bash",
      toolInput: .object([:])
    )
    let held = Task { await broker.hold(hook, zmxSession: nil) }
    try await eventually { await !(broker.held).isEmpty }
    await #expect(throws: BroadcastOffer.changed) {
      try await registry.broadcast("Continue", sessionID: "fixture:docs", revision: original)
    }
    #expect(await source.recordedWrites.isEmpty)
    await broker.shutdown()
    _ = await held.value
  }
}
