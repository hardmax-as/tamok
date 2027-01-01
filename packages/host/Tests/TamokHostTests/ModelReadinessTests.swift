import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// When a session counts as ready for a model or effort switch, and that the app is offered a switch only when the
/// host's write gate (`ModelCommand.requireReady` on a fresh source read) would accept it.
@Suite(.timeLimit(.minutes(5)))
struct ModelReadinessTests {
  /// Claude Code reports `working` (program status, and `shell` in its state file) while background shells outlive the
  /// turn. Its turn has ended and its input line takes `/model`, so the keeper row is idle, with the work still shown.
  @Test func backgroundShellsAfterAFinishedTurnAreReadyButARunningTurnIsNot() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let end = try #require(ISODate.parse("2026-11-29T10:00:03Z"))
    let runner = FakeCommandRunner { _ in .ok("") }
    let enricher = ClaudeCodeEnricher(
      configuration: .init(baseDirectory: temp.url, claudeExecutable: nil), runner: runner
    )
    _ = try temp.write("projects/-fixture/example.jsonl", Fixture.text("synthetic/claude/retained-shell.jsonl"))
    let record: [String: Any] = [
      "pid": 7, "sessionId": "example", "cwd": "/fixture", "kind": "interactive", "status": "shell",
      "statusUpdatedAt": end.addingTimeInterval(-3).timeIntervalSince1970 * 1000,
    ]
    var live = try #require(ClaudeParsers.stateFile(JSONTest.data(record)))
    let shells = await enricher.enrichment(for: live)
    #expect(shells.backgroundShellsAfterTurn)

    let working = try KeeperRow(bytes: Array("working\t\t\tclaude-code\t\t".utf8))
      .session(id: "keeper:r-0000000001", previous: nil, now: end)
    #expect(working.state == .working)
    var row = working.withIdentity(KeeperIdentity.Found(agent: .claude, enrichment: shells, cwd: "/fixture"))
    #expect(row.state == .idle)
    #expect(row.backgroundWork == true)
    row.capabilities.insert(.sendText)
    #expect(ModelCommand.canSwitchLive(row, sourceState: row.state))
    #expect(throws: Never.self) { try ModelCommand.requireReady(row, expectedAgent: "claude") }

    live.status = "busy"
    let busy = await enricher.enrichment(for: live)
    #expect(!busy.backgroundShellsAfterTurn)
    row = working.withIdentity(KeeperIdentity.Found(agent: .claude, enrichment: busy, cwd: "/fixture"))
    #expect(row.state == .working)
    #expect(row.backgroundWork == nil)
    row.capabilities.insert(.sendText)
    #expect(!ModelCommand.canSwitchLive(row, sourceState: row.state))
    #expect(throws: WireError.self) { try ModelCommand.requireReady(row, expectedAgent: "claude") }
  }

  /// A permission prompt or question still wins over background shells.
  @Test func backgroundShellsNeverHideABlockedAgent() throws {
    let blocked = try KeeperRow(bytes: Array("blocked\tpermission\t\tclaude-code\t\t".utf8))
      .session(id: "keeper:r-0000000002", previous: nil, now: Date())
    var enrichment = AgentEnrichment(agent: .claude, agentSessionID: "example", state: .idle, statusSource: .stateFile)
    enrichment.backgroundShellsAfterTurn = true
    let row = blocked.withIdentity(KeeperIdentity.Found(agent: .claude, enrichment: enrichment))
    #expect(row.state == .needsYou(reason: .permission))
  }

  /// The owner's case (1 Jan 2027): the terminal still reported `working`, a newer Claude Code `idle_prompt` hook made
  /// the merged row "waiting for input", the host advertised `.switchModel`, and the phone sent a switch that
  /// `requireReady` then refused after reading the terminal afresh. Both must agree.
  @Test func switchIsOfferedOnlyWhenTheSourceItselfIsReady() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let registry = host.runtime.registry
    let conversation = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
    let session = SessionSummary(
      id: "shells",
      title: "Background shells",
      agent: "claude",
      agentSessionID: conversation,
      source: "fixture",
      cwd: "/Users/demo/dev/app",
      state: .working,
      statusSource: .programStatus,
      updatedAt: Date().addingTimeInterval(-120),
      capabilities: FixtureSource.allCapabilities
    )
    await host.fixture.add(session)
    await registry.refresh(sourceID: "fixture")
    await registry.record(HookSignal(
      agentSessionID: conversation, agent: .claude, state: .needsYou(reason: .input), at: Date()
    ))
    let merged = try #require(await registry.session("fixture:shells"))
    #expect(merged.state == .needsYou(reason: .input))
    #expect(!merged.capabilities.contains(.switchModel))
    await #expect(throws: WireError.self) {
      try await ModelCommand.requireReady(registry.modelSession("fixture:shells"), expectedAgent: "claude")
    }

    var idle = session
    idle.state = .idle
    idle.updatedAt = Date().addingTimeInterval(-60)
    await host.fixture.add(idle)
    await registry.refresh(sourceID: "fixture")
    #expect(await registry.session("fixture:shells")?.capabilities.contains(.switchModel) == true)
    try await ModelCommand.requireReady(registry.modelSession("fixture:shells"), expectedAgent: "claude")
  }
}
