import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Claude Code subagents (TAM-47) against scrubbed real files from Claude Code 2.1.332
/// (docs/versions/2026-11-28-claude-subagents.md). The contract test fails loudly when a field Tamok reads
/// disappears from the format.
@Suite(.timeLimit(.minutes(5)))
struct ClaudeSubagentTests {
  static let directory = "real/claude/subagents"
  /// Fixture agents: a background run that completed, one whose notification says failed, a foreground run.
  static let completed = "afad56ff5c8c8f644"
  static let failed = "aac52912a1f50aee4"
  static let foreground = "a34d30e28f99db17c"
  static let sessionId = "11111111-2222-4333-8444-555555555555"
  static let cwd = "/Users/example/repo"

  // MARK: Contract

  @Test func realFilesKeepTheFieldsTamokReads() throws {
    for id in [Self.completed, Self.failed, Self.foreground] {
      let meta = try #require(try JSONTest.object(Fixture.data("\(Self.directory)/agent-\(id).meta.json")))
      #expect(meta["agentType"] is String, "meta.json lost agentType")
      #expect(meta["description"] is String, "meta.json lost description")
      #expect((meta["toolUseId"] as? String)?.hasPrefix("toolu_") == true, "meta.json lost toolUseId")
      #expect(meta["finished"] as? Bool == true, "a finished agent's meta.json lost finished")
      #expect(["background", "foreground"].contains(meta["requestShape"] as? String))
    }

    let lines = try Fixture.lines("\(Self.directory)/agent-\(Self.completed).jsonl")
    let messages = lines.filter { ["user", "assistant"].contains($0["type"] as? String) }
    #expect(!messages.isEmpty)
    #expect(lines.allSatisfy { $0["agentId"] as? String == Self.completed }, "subagent lines lost agentId")
    #expect(messages.allSatisfy { $0["isSidechain"] as? Bool == true }, "subagent lines lost isSidechain")
    #expect(messages.allSatisfy { ISODate.parse($0["timestamp"]) != nil }, "subagent lines lost timestamp")
    #expect(messages.allSatisfy { $0["sessionId"] is String }, "subagent lines lost the parent's sessionId")
    #expect(messages.first?.keys.contains("parentUuid") == true && messages.first?["parentUuid"] is NSNull)

    let parent = try Fixture.lines("\(Self.directory)/parent.jsonl")
    let agentCalls = parent.flatMap { line -> [[String: Any]] in
      let blocks = (line["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
      return blocks.filter { $0["type"] as? String == "tool_use" && $0["name"] as? String == "Agent" }
    }
    #expect(!agentCalls.isEmpty, "no Agent tool_use in the parent transcript")
    #expect(agentCalls.allSatisfy { ($0["input"] as? [String: Any])?["description"] is String })
    let results = parent.compactMap { $0["toolUseResult"] as? [String: Any] }
    #expect(results.contains { $0["status"] as? String == "async_launched" && $0["agentId"] is String })
    #expect(results.contains { $0["status"] as? String == "completed" && $0["agentId"] is String })
    let queued = parent.compactMap { $0["attachment"] as? [String: Any] }
      .filter { ($0["origin"] as? [String: Any])?["kind"] as? String == "task-notification" }
    #expect(!queued.isEmpty, "notifications no longer arrive as queued_command attachments")
    #expect(queued.allSatisfy { $0["type"] as? String == "queued_command" && $0["prompt"] is String })
    let inline = parent.filter {
      $0["type"] as? String == "user"
        && ((($0["message"] as? [String: Any])?["content"] as? String)?.contains("<task-notification>") ?? false)
    }
    #expect(!inline.isEmpty, "notifications no longer arrive as user lines")
  }

  /// In the real sample four agents failed, were continued and then completed: the newest notification wins.
  @Test func parentNotificationsGiveEachAgentsEnd() throws {
    let data = try Fixture.data("\(Self.directory)/parent.jsonl")
    let ends = ClaudeParsers.subagentEnds(data)
    #expect(ends[Self.completed] == .done)
    #expect(ends[Self.failed] == .done, "failed, then continued and completed")
    #expect(ends.count == 10)
    #expect(ends.keys.allSatisfy { ClaudeParsers.isAgentID($0) })

    // Cut the parent before the agents were continued: the three queued notifications and one user line say failed.
    let lines = data.split(separator: UInt8(ascii: "\n"))
    let cut = try #require(lines.firstIndex { $0.firstRange(of: Data("19:54:08".utf8)) != nil })
    let early = ClaudeParsers.subagentEnds(Data(lines[..<cut].joined(separator: [UInt8(ascii: "\n")])))
    #expect(early[Self.failed] == .failed)
    #expect(early.values.filter { $0 == .failed }.count == 4)
  }

  @Test func metaParserReadsTheRealFile() throws {
    let data = try Fixture.data("\(Self.directory)/agent-\(Self.foreground).meta.json")
    let meta = try #require(ClaudeParsers.subagentMeta(data))
    #expect(meta.agentType == "web-fetch")
    #expect(meta.description == "description placeholder 1")
    #expect(meta.finished)
  }

  @Test func agentIDsAreStrict() {
    #expect(ClaudeParsers.isAgentID(Self.completed))
    #expect(!ClaudeParsers.isAgentID("../../etc/passwd"))
    #expect(!ClaudeParsers.isAgentID("bcev7qsae"), "background Bash task ids are not agents")
    #expect(!ClaudeParsers.isAgentID("a" + String(repeating: "0", count: 80)))
  }

  // MARK: Enricher

  static func meta(_ description: String, finished: Bool = false) -> Data {
    var object: [String: Any] = [
      "agentType": "Explore", "description": description, "toolUseId": "toolu_test", "requestShape": "background",
    ]
    if finished {
      object["finished"] = true
    }
    return JSONTest.data(object)
  }

  static let runningLines = [
    JSONTest.line([
      "type": "user", "isSidechain": true, "agentId": "a1111111111111111", "uuid": "u1", "parentUuid": NSNull(),
      "timestamp": "2026-11-28T09:00:00Z", "message": ["role": "user", "content": "Map the parser module"],
    ]),
    JSONTest.line([
      "type": "assistant", "isSidechain": true, "agentId": "a1111111111111111", "uuid": "u2",
      "parentUuid": "u1",
      "timestamp": "2026-11-28T09:01:00Z", "message": ["role": "assistant", "content": [
        ["type": "tool_use", "id": "toolu_1", "name": "Bash", "input": ["command": "swift test --filter Parser"]],
      ]],
    ]),
  ].joined(separator: "\n") + "\n"

  /// A fixture `~/.claude` with the real parent and three real agents, plus synthetic ones for the states the
  /// real sample lacks: running, killed, stale and old.
  func makeBase(_ temp: TempDirectory) throws -> URL {
    let slug = ClaudeParsers.projectSlug(cwd: Self.cwd)
    let project = "claude/projects/\(slug)"
    var parent = try Fixture.text("\(Self.directory)/parent.jsonl")
    parent += JSONTest.line([
      "type": "attachment", "timestamp": "2026-11-28T10:00:00Z",
      "attachment": [
        "type": "queued_command", "origin": ["kind": "task-notification"],
        "prompt": "<task-notification>\n<task-id>a4444444444444444</task-id>\n<status>killed</status>\n"
          + "</task-notification>",
      ],
    ]) + "\n"
    parent += JSONTest.line([
      "type": "user", "timestamp": "2026-11-28T10:01:00Z",
      "message": [
        "role": "user",
        "content": "<task-notification>\n<task-id>a5555555555555555</task-id>\n"
          + "<status>failed</status>\n<summary>Agent failed</summary>\n</task-notification>",
      ],
    ]) + "\n"
    _ = try temp.write("\(project)/\(Self.sessionId).jsonl", parent)
    let agents = "\(project)/\(Self.sessionId)/subagents"
    for id in [Self.completed, Self.failed, Self.foreground] {
      _ = try temp.write("\(agents)/agent-\(id).meta.json", Fixture.data("\(Self.directory)/agent-\(id).meta.json"))
    }
    let realLines = try Fixture.data("\(Self.directory)/agent-\(Self.completed).jsonl")
    _ = try temp.write("\(agents)/agent-\(Self.completed).jsonl", realLines)

    let running = Self.runningLines
    _ = try temp.write("\(agents)/agent-a1111111111111111.meta.json", Self.meta("Map the parser"))
    _ = try temp.write("\(agents)/agent-a1111111111111111.jsonl", running)
    let twoHoursAgo = Date().addingTimeInterval(-7200)
    _ = try temp.write("\(agents)/agent-a2222222222222222.meta.json", Self.meta("Went quiet"), modified: twoHoursAgo)
    _ = try temp.write("\(agents)/agent-a2222222222222222.jsonl", running, modified: twoHoursAgo)
    let threeDaysAgo = Date().addingTimeInterval(-3 * 86400)
    let old = Self.meta("Old", finished: true)
    _ = try temp.write("\(agents)/agent-a3333333333333333.meta.json", old, modified: threeDaysAgo)
    _ = try temp.write("\(agents)/agent-a3333333333333333.jsonl", running, modified: threeDaysAgo)
    _ = try temp.write("\(agents)/agent-a4444444444444444.meta.json", Self.meta("Stopped by the user"))
    _ = try temp.write("\(agents)/agent-a5555555555555555.meta.json", Self.meta("Broke", finished: true))
    _ = try temp.write("\(agents)/notes.txt", "not an agent")
    _ = try temp.write("\(agents)/agent-..%2F.jsonl", "bad name")
    return temp.url.appending(path: "claude")
  }

  func enricher(_ temp: TempDirectory) throws -> ClaudeCodeEnricher {
    try ClaudeCodeEnricher(
      configuration: .init(baseDirectory: makeBase(temp), claudeExecutable: nil),
      runner: FakeCommandRunner { _ in nil }
    )
  }

  @Test func listsSubagentsWithStatusTitleAndActivity() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let enricher = try enricher(temp)
    let list = await enricher.subagents(sessionId: Self.sessionId, cwd: Self.cwd)
    let byID = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })

    let running = try #require(byID["a1111111111111111"])
    #expect(running.status == .running)
    #expect(running.title == "Map the parser")
    #expect(running.agentType == "Explore")
    #expect(running.activityLine == "$ swift test --filter Parser")
    #expect(running.startedAt == ISODate.parse("2026-11-28T09:00:00Z"))
    #expect(running.lastActivityAt == ISODate.parse("2026-11-28T09:01:00Z"))

    #expect(byID[Self.completed]?.status == .done)
    #expect(byID[Self.completed]?.title == "description placeholder 1")
    #expect(byID[Self.completed]?.activityLine == nil, "only running subagents carry an activity line")
    #expect(byID[Self.failed]?.status == .done, "failed, continued, completed: the newest notification wins")
    #expect(byID["a5555555555555555"]?.status == .failed, "failed comes from the parent's notification")
    #expect(byID[Self.foreground]?.status == .done, "a finished foreground run is done")
    #expect(byID["a4444444444444444"]?.status == .stopped, "killed means stopped by the user")
    #expect(byID["a2222222222222222"]?.status == .unknown, "no end and no write for an hour is unknown")
    #expect(byID["a3333333333333333"] == nil, "finished runs older than a day are left out")
    #expect(list.count == 7)
  }

  @Test func enrichmentCarriesTheSubagents() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let base = try makeBase(temp)
    let session: [String: Any] = [
      "pid": 4242, "sessionId": Self.sessionId, "cwd": Self.cwd, "status": "busy", "updatedAt": 1_795_800_100_000,
    ]
    _ = try temp.write("claude/sessions/4242.json", JSONTest.data(session))
    let enricher = ClaudeCodeEnricher(
      configuration: .init(baseDirectory: base, claudeExecutable: nil),
      runner: FakeCommandRunner { _ in nil }
    )
    let enrichment = try #require(await enricher.enrich(pids: [4242])[4242])
    #expect(enrichment.subagents?.count == 7)
    #expect(enrichment.subagents?.contains { $0.id == "a1111111111111111" && $0.status == .running } == true)
  }

  @Test func readsOneSubagentsTranscriptIncludingSidechainLines() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let enricher = try enricher(temp)
    let entries = try #require(await enricher.subagentTranscript(
      sessionId: Self.sessionId, cwd: Self.cwd, agentID: "a1111111111111111", limit: 50
    ))
    #expect(entries.map(\.role) == [.user, .tool])
    #expect(entries.first?.text == "Map the parser module")
    #expect(entries.last?.toolName == "Bash")

    let real = try #require(await enricher.subagentTranscript(
      sessionId: Self.sessionId, cwd: Self.cwd, agentID: Self.completed, limit: 50
    ))
    #expect(!real.isEmpty, "the real subagent transcript yields entries")

    #expect(await enricher.subagentTranscript(
      sessionId: Self.sessionId, cwd: Self.cwd, agentID: "../x", limit: 5
    ) == nil)
    #expect(await enricher.subagentTranscript(
      sessionId: Self.sessionId, cwd: Self.cwd, agentID: "a9999999999999999", limit: 5
    ) == nil)
  }

  @Test func theParentTranscriptStillHidesSidechainLines() throws {
    let data = try Fixture.data("\(Self.directory)/agent-\(Self.completed).jsonl")
    #expect(ClaudeParsers.transcript(data, limit: 100).isEmpty)
    #expect(!ClaudeParsers.transcript(data, limit: 100, includeSidechain: true).isEmpty)
  }
}
