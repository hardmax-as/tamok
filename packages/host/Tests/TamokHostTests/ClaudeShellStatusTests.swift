import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct ClaudeShellStatusTests {
  @Test func completedTurnWithRetainedShellKeepsItsInboxTime() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let end = try #require(ISODate.parse("2026-11-29T10:00:03Z"))
    let reply = try #require(ISODate.parse("2026-11-29T10:00:02Z"))
    let start = end.addingTimeInterval(-3)
    let runner = FakeCommandRunner { _ in .ok("") }
    let enricher = ClaudeCodeEnricher(
      configuration: .init(baseDirectory: temp.url, claudeExecutable: nil),
      runner: runner
    )
    let transcript = "projects/-fixture/example.jsonl"
    let lines = try Fixture.text("synthetic/claude/retained-shell.jsonl")
    let metadataUpdate = end.addingTimeInterval(3 * 86400)
    _ = try temp.write(transcript, lines, modified: metadataUpdate)
    let record: [String: Any] = [
      "pid": 7, "sessionId": "example", "cwd": "/fixture", "kind": "interactive", "status": "shell",
      "statusUpdatedAt": start.timeIntervalSince1970 * 1000, "updatedAt": metadataUpdate.timeIntervalSince1970 * 1000,
    ]
    var session = try #require(ClaudeParsers.stateFile(JSONTest.data(record)))
    let idle = await enricher.enrichment(for: session)
    let summary = await TerminalSummary(
      id: "zmx:example",
      source: "zmx",
      agent: .claude,
      enrichment: idle,
      placeholder: "example"
    ).make(worktrees: WorktreeResolver(runner: runner))
    #expect(summary.state == .idle)
    #expect(summary.inboxRow?.lastActivityAt == reply)
    #expect(summary.updatedAt == end)

    session.status = "busy"
    #expect(await enricher.enrichment(for: session).state == .working)
    session.status = "waiting"
    session.waitingFor = "permission"
    #expect(await enricher.enrichment(for: session).state == .needsYou(reason: .permission))
    session.status = "shell"
    session.waitingFor = nil
    session.updatedAt = end.addingTimeInterval(60)
    // Native presence can report the retained local task after writing the turn end.
    #expect(await enricher.enrichment(for: session).state == .idle)
    let notice = "<task-notification><task-id>bfixture1</task-id><status>completed</status></task-notification>"
    let finished = JSONTest.claudeLine("user", "notice", content: notice)
    _ = try temp.write(transcript, lines + "\n" + finished)
    #expect(await enricher.enrichment(for: session).state == .working)
    session.updatedAt = start
    let prompt = JSONTest.claudeLine("user", "next", content: "Next", extra: ["timestamp": "2026-11-29T10:02:00Z"])
    _ = try temp.write(transcript, lines + "\n" + prompt)
    #expect(await enricher.enrichment(for: session).state == .working)
  }
}
