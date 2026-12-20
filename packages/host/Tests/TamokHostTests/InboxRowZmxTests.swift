import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Inbox row fields from the zmx adapter end to end (TAM-39, TAM-16), with fakes and fixture files.
@Suite(.timeLimit(.minutes(5)))
struct InboxRowZmxTests {
  @Test func lastActivityComesFromTheTranscriptNotTheMtime() async throws {
    let fixtureCreation = Date()
    let world = try ZmxSourceTests.makeWorld()
    defer { world.temp.cleanup() }
    let sessions = try await world.source.discover()

    let claude = try #require(sessions.first { $0.id.hasPrefix("zmx:supa-claude~") })
    let expected = try ClaudeParsers.tailActivity(Fixture.data("real/claude/transcript.jsonl")).lastActivityAt
    #expect(expected != nil)
    #expect(claude.inboxRow?.lastActivityAt == expected)
    // Both timestamps predate the creation of this copy of the transcript.
    #expect(claude.updatedAt < fixtureCreation)

    let codex = try #require(sessions.first { $0.id.hasPrefix("zmx:supa-codex~") })
    let stamps = try JSONLines.objects(Fixture.data("real/codex/rollout.jsonl"))
      .compactMap { ISODate.parse($0["timestamp"]) }
    #expect(codex.inboxRow?.lastActivityAt == stamps.last)

    let shell = try #require(sessions.first { $0.id.hasPrefix("zmx:plain~") })
    #expect(shell.inboxRow == nil)
  }

  /// Metadata lines appended while idle change the file but not the last activity; a new message does.
  @Test func idleMetadataDoesNotMoveLastActivity() async throws {
    let first = JSONTest.claudeLine("assistant", "a1", content: "Done.", extra: ["timestamp": "2026-11-27T21:17:00Z"])
    let world = try ZmxSourceTests.makeWorld(claudeTranscript: first + "\n")
    defer { world.temp.cleanup() }
    let before = try await world.source.discover().first { $0.id.hasPrefix("zmx:supa-claude~") }
    #expect(before?.inboxRow?.lastActivityAt == ISODate.parse("2026-11-27T21:17:00Z"))

    let slug = ClaudeParsers.projectSlug(cwd: "/Users/example/claude-repo/.claude/worktrees/agent-1")
    let path = "claude/projects/\(slug)/\(ZmxSourceTests.sessionID).jsonl"
    let idle = [
      first,
      JSONTest.line(["type": "permission-mode", "permissionMode": "auto"]),
      JSONTest.line(["type": "system", "subtype": "away_summary", "timestamp": "2026-11-28T06:31:00Z"]),
    ].joined(separator: "\n") + "\n"
    _ = try world.temp.write(path, idle, modified: Date())
    let after = try await world.source.discover().first { $0.id.hasPrefix("zmx:supa-claude~") }
    #expect(after?.inboxRow?.lastActivityAt == ISODate.parse("2026-11-27T21:17:00Z"))

    #expect(after?.updatedAt == before?.updatedAt)

    let next = JSONTest.claudeLine("user", "u2", content: "Next", extra: ["timestamp": "2026-11-28T08:00:00Z"])
    _ = try world.temp.write(path, idle + next + "\n", modified: Date().addingTimeInterval(5))
    let moved = try await world.source.discover().first { $0.id.hasPrefix("zmx:supa-claude~") }
    #expect(moved?.inboxRow?.lastActivityAt == ISODate.parse("2026-11-28T08:00:00Z"))
  }

  /// A working agent whose transcript ends with the user's prompt gets the screen's status line.
  @Test func screenFallbackForAWorkingAgent() async throws {
    let prompt = JSONTest.claudeLine("user", "u1", content: "Go", extra: ["timestamp": "2026-11-28T08:00:00Z"])
    let screen = try Fixture.text("real/screens/claude-working.txt")
    let world = try ZmxSourceTests.makeWorld(claudeTranscript: prompt + "\n") { request in
      request.arguments.first == "history" && !request.arguments.contains("--vt") ? .ok(screen) : nil
    }
    defer { world.temp.cleanup() }
    let claude = try await world.source.discover().first { $0.id.hasPrefix("zmx:supa-claude~") }
    #expect(claude?.inboxRow?.activityLine == "Tinkering… · 1s · thinking with high effort")
    // One plain-screen read per agent session per discovery, shared with the dialog check (TAM-19);
    // shells are never read.
    let reads = world.runner.requests(ZmxSourceTests.zmx, ["history"])
    #expect(reads.map(\.arguments) == [["history", "supa-claude", "--screen"], ["history", "supa-codex", "--screen"]])
    #expect(reads.allSatisfy { $0.maxOutputBytes == WireLimits.maxScreenBytes })
  }

  /// With a transcript line the screen's status line is not used; the screen is read once, for the dialog
  /// check only (TAM-19).
  @Test func transcriptLineNeedsNoScreen() async throws {
    let tool = JSONTest.claudeLine(
      "assistant", "a1", content: [["type": "tool_use", "name": "Bash", "input": ["command": "pnpm test"]]],
      extra: ["timestamp": "2026-11-28T08:00:00Z"]
    )
    let world = try ZmxSourceTests.makeWorld(claudeTranscript: tool + "\n")
    defer { world.temp.cleanup() }
    let claude = try await world.source.discover().first { $0.id.hasPrefix("zmx:supa-claude~") }
    #expect(claude?.inboxRow?.activityLine == "$ pnpm test")
    #expect(world.runner.requests(ZmxSourceTests.zmx, ["history", "supa-claude"]).count == 1)
  }
}
