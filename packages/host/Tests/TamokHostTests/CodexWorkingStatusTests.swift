import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct CodexWorkingStatusTests {
  @Test func longTurnWithoutItsStartInTheTailStaysWorking() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let tail = try Fixture.text("real/codex/working-tail.jsonl")
    for record in tail.split(separator: "\n") {
      #expect(CodexParsers.turnStatus(Data(record.utf8)).inTurn == true)
    }
    let meta = JSONTest.line(["type": "session_meta", "payload": ["id": "thread", "cwd": "/work"]])
    let start = JSONTest.line(["type": "event_msg", "payload": ["type": "task_started"]])
    let end = JSONTest.line(["type": "event_msg", "payload": ["type": "task_complete"]])
    let path = "sessions/2026/11/28/rollout-test.jsonl"
    let content = [meta, start, String(repeating: " ", count: 4096), tail].joined(separator: "\n")
    _ = try temp.write(path, content)
    let enricher = CodexEnricher(configuration: .init(baseDirectory: temp.url, statusTailBytes: tail.utf8.count + 1))
    let process = CodexProcess(pid: 12, cwd: "/work", startedAt: Date().addingTimeInterval(-7200))
    #expect(await enricher.enrich(processes: [process])[12]?.state == .working)
    _ = try temp.write(path, content + end + "\n")
    #expect(await enricher.enrich(processes: [process])[12]?.state == .idle)
  }

  @Test func housekeepingDoesNotReopenACompletedTurn() throws {
    let tail = try Fixture.text("real/codex/working-tail.jsonl")
    let end = JSONTest.line([
      "timestamp": "2026-11-28T18:25:00Z",
      "type": "event_msg",
      "payload": ["type": "turn_aborted"],
    ])
    let usage = try #require(tail.split(separator: "\n").last)
    let status = CodexParsers.turnStatus(Data((tail + end + "\n" + usage).utf8))
    #expect(status.inTurn == false)
    #expect(status.lastEnd == "turn_aborted")
    #expect(status.lastEventAt == ISODate.parse("2026-11-28T18:25:00Z"))
  }

  @Test func forwardedHooksUpdateTheTerminalRowByThreadID() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let world = try ZmxSourceTests.makeWorld()
    defer { world.temp.cleanup() }
    let registry = host.runtime.registry
    await registry.add(world.source)
    let lines = try Fixture.text("real/codex/hooks.jsonl").split(separator: "\n")
    #expect(lines.count == 4)
    for (line, event) in zip(lines, ["UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop"]) {
      let parsed = try ClaudeHookEvent.parse(Data(line.utf8))
      #expect(parsed.state == (event == "Stop" ? .idle : .working))
      let request = try #require(HookForwarder.request(
        agent: "codex", arguments: [
          event,
          "--socket",
          HookSocket.address(directory: host.runtime.config.dataDirectory).path,
        ], stdin: Data(line.utf8), environment: [:]
      ))
      _ = await HookForwarder.forward(request)
      let row = try #require(await registry.sessions.first { $0.id.hasPrefix("zmx:supa-codex~") })
      #expect(row.statusSource == .hook)
      #expect(row.state == (event == "Stop" ? .idle : .working))
      #expect(await registry.session("hook:" + ZmxSourceTests.threadID) == nil)
    }
  }

  @Test func screenHistoryAndCompletedRolloutsStayIdle() async throws {
    let live = try Fixture.text("real/screens/codex-working.txt")
    let history = "• Working (5s • esc to interrupt)\n• Finished the tests.\n› Example prompt"
    #expect(ScreenActivity.codexWorkingLine(history) == nil)
    let world = try ZmxSourceTests.makeWorld(screens: ["supa-codex": live])
    defer { world.temp.cleanup() }
    let sessions = try await world.source.discover()
    let row = try #require(sessions.first { $0.agent == "codex" })
    #expect(row.state == .idle && row.statusSource == .stateFile)
  }

  @Test func ambiguousDirectoryKeepsTheHookOnItsOwnCodexRow() async {
    let time = Date()
    let registry = SessionRegistry(now: { time })
    let first = SessionSummary(
      id: "one",
      title: "One",
      agent: "codex",
      source: "zmx",
      cwd: "/work",
      state: .unknown,
      statusSource: .heuristic,
      updatedAt: time
    )
    var second = first
    second.id = "two"
    let source = FixtureSource(id: "zmx", sessions: [first, second])
    await registry.register(source)
    await registry.refreshAll()
    var signal = HookSignal(
      agentSessionID: "thread",
      agent: .codex,
      cwd: "/work/",
      state: .working,
      at: time.addingTimeInterval(-60)
    )
    await registry.record(signal)
    #expect(await registry.session("hook:thread")?.agent == "codex")
    #expect(await registry.session("zmx:one")?.state == .unknown)
    signal.zmxSession = "two"
    await registry.record(signal)
    #expect(await registry.session("zmx:two")?.statusSource == .hook)
    #expect(await registry.session("hook:thread") == nil)
  }

  @Test(arguments: ["working", "waiting"])
  func screenFallbackWhenRolloutIsUnavailable(shape: String) async throws {
    let screen = try Fixture.text("real/screens/codex-\(shape).txt")
    let world = try ZmxSourceTests.makeWorld(screens: ["supa-codex": screen])
    defer { world.temp.cleanup() }
    try FileManager.default.removeItem(at: world.temp.url.appending(path: "codex"))
    let sessions = try await world.source.discover()
    let row = try #require(sessions.first { $0.agent == "codex" })
    #expect(row.state == .working)
    #expect(row.statusSource == .heuristic)
  }
}
