import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Contract tests against scrubbed real files (Claude Code 2.1.332): they fail when a field the
/// parsers rely on disappears from the format.
@Suite(.timeLimit(.minutes(5)))
struct ClaudeFormatContractTests {
  @Test func agentsListKeepsTheFieldsTheEnricherReads() throws {
    let array = try #require(try JSONTest.array(Fixture.data("real/claude/agents.json")))
    #expect(!array.isEmpty)
    for item in array {
      for key in ["pid", "sessionId", "cwd", "status", "name", "startedAt", "kind"] {
        #expect(item[key] != nil, "claude agents --json lost \(key)")
      }
      #expect(item["pid"] is NSNumber)
      #expect(["busy", "idle", "waiting", "shell"].contains(item["status"] as? String ?? ""))
    }
    let parsed = try #require(try ClaudeParsers.agentsList(Fixture.data("real/claude/agents.json")))
    #expect(parsed.count == array.count)
  }

  @Test func sessionStateFileKeepsItsFields() throws {
    let object = try #require(try JSONTest.object(Fixture.data("real/claude/session.json")))
    for key in ["pid", "sessionId", "cwd", "status", "name", "statusUpdatedAt", "updatedAt", "startedAt"] {
      #expect(object[key] != nil, "~/.claude/sessions/<pid>.json lost \(key)")
    }
    let session = try #require(try ClaudeParsers.stateFile(Fixture.data("real/claude/session.json")))
    #expect(session.updatedAt != nil)
    #expect(session.sessionId == object["sessionId"] as? String)
  }

  @Test func transcriptLinesKeepTheirShape() throws {
    let lines = try Fixture.lines("real/claude/transcript.jsonl")
    let messages = lines.filter { ["user", "assistant"].contains($0["type"] as? String ?? "") }
    #expect(messages.count >= 6)
    var toolUses = 0
    for line in messages {
      for key in ["uuid", "timestamp", "message", "type"] {
        #expect(line[key] != nil, "transcript line lost \(key)")
      }
      let message = try #require(line["message"] as? [String: Any])
      #expect(message["content"] != nil, "message lost content")
      for block in message["content"] as? [[String: Any]] ?? [] where block["type"] as? String == "tool_use" {
        #expect(block["name"] is String, "tool_use lost name")
        #expect(block["input"] is [String: Any], "tool_use lost input")
        toolUses += 1
      }
    }
    #expect(toolUses > 0)
    let titles = lines.filter { $0["type"] as? String == "custom-title" }
    #expect(!titles.isEmpty)
    #expect(titles.allSatisfy { $0["customTitle"] is String }, "custom-title lost customTitle")
  }

  @Test func realTranscriptParsesIntoEntries() throws {
    let entries = try ClaudeParsers.transcript(Fixture.data("real/claude/transcript.jsonl"), limit: 1000)
    #expect(entries.contains { $0.role == .assistant })
    #expect(entries.contains { $0.role == .tool && $0.toolName != nil })
    #expect(entries.allSatisfy { $0.text.count <= WireLimits.maxTextCharacters })
    let titles = try ClaudeParsers.titles(Fixture.data("real/claude/transcript.jsonl"))
    #expect(titles.customTitle != nil)
  }
}

@Suite(.timeLimit(.minutes(5)))
struct ClaudeParserTests {
  typealias JSONLine = JSONTest

  @Test func statusMapping() {
    #expect(ClaudeParsers.state(status: "busy", waitingFor: nil) == .working)
    #expect(ClaudeParsers.state(status: "shell", waitingFor: nil) == .working)
    #expect(ClaudeParsers.state(status: "idle", waitingFor: nil) == .idle)
    // A panel the user opened (/usage, /config …) reports "dialog open": not a choice for the user.
    #expect(ClaudeParsers.state(status: "waiting", waitingFor: "dialog open") == .idle)
    #expect(ClaudeParsers.state(status: "waiting", waitingFor: nil) == .needsYou(reason: .input))
    #expect(ClaudeParsers.state(status: "waiting", waitingFor: "permission") == .needsYou(reason: .permission))
    #expect(ClaudeParsers.state(status: "something-new", waitingFor: nil) == .unknown)
  }

  @Test func transcriptSkipsMetaSystemTextAndToolResults() {
    let assistantBlocks: [[String: Any]] = [
      ["type": "thinking", "thinking": "hmm"],
      ["type": "text", "text": "Looking."],
      ["type": "tool_use", "name": "Bash", "input": ["command": "ls -la\n/tmp", "description": "List"]],
    ]
    let lines = [
      JSONLine.claudeLine("user", "u1", content: "Fix the bug", extra: ["timestamp": "2026-11-27T10:00:00.000Z"]),
      JSONLine.claudeLine("user", "u2", content: "meta", extra: ["isMeta": true]),
      JSONLine.claudeLine("user", "u3", content: "<command-name>/clear</command-name>"),
      JSONLine.claudeLine("user", "u4", content: [["type": "tool_result", "content": "secret output"]]),
      JSONLine.claudeLine("assistant", "a1", content: assistantBlocks, extra: ["timestamp": "2026-11-27T10:00:01Z"]),
      JSONLine.claudeLine("assistant", "a2", content: "side", extra: ["isSidechain": true]),
      "not json",
    ].joined(separator: "\n")
    let entries = ClaudeParsers.transcript(Data(lines.utf8), limit: 10)
    #expect(entries.map(\.role) == [.user, .assistant, .tool])
    #expect(entries[0].text == "Fix the bug")
    #expect(entries[0].timestamp != nil)
    #expect(entries[1].text == "Looking.")
    #expect(entries[2].toolName == "Bash")
    #expect(entries[2].text == "ls -la /tmp")
    #expect(entries[2].id == "a1:2")
    #expect(ClaudeParsers.transcript(Data(lines.utf8), limit: 1).map(\.role) == [.tool])
  }

  static func queued(
    _ uuid: String, prompt: Any, origin: [String: Any], isMeta: Bool = false,
    timestamp: String = "2026-11-27T10:00:05.000Z"
  ) -> String {
    var attachment: [String: Any] = [
      "type": "queued_command", "prompt": prompt, "origin": origin, "commandMode": "prompt",
      "delivery_id": "d-\(uuid)", "source_uuid": "s-\(uuid)", "timestamp": timestamp,
    ]
    if isMeta {
      attachment["isMeta"] = true
    }
    return JSONLine.line(["type": "attachment", "uuid": uuid, "attachment": attachment])
  }

  @Test func aMessagePastedWhileTheAgentWorkedIsShownWithoutItsWrapper() {
    let pasted = "<pasted_content id=\"0bcd\">\nInstall them all\n\nWhat is the status?\n</pasted_content id=\"0bcd\">"
    let lines = [
      Self.queued("q1", prompt: pasted, origin: ["kind": "human"]),
      JSONLine.claudeLine("user", "u1", content: pasted),
      JSONLine.claudeLine("user", "u2", content: "<command-name>/clear</command-name>"),
    ].joined(separator: "\n")
    let entries = ClaudeParsers.transcript(Data(lines.utf8), limit: 10)
    #expect(entries.map(\.text) == ["Install them all\n\nWhat is the status?"])
    #expect(entries.first?.role == .user)
  }

  @Test func compactionSummaryIsASystemEntryNeverAUserMessage() {
    let lines = [
      JSONLine.claudeLine(
        "user",
        "c1",
        content: "Summary of the earlier conversation.",
        extra: ["isCompactSummary": true]
      ),
      JSONLine.claudeLine("user", "u1", content: "Carry on"),
    ].joined(separator: "\n")
    let entries = ClaudeParsers.transcript(Data(lines.utf8), limit: 10)
    #expect(entries.map(\.role) == [.system, .user])
    #expect(entries[0].kind == .compactionSummary)
    #expect(entries[0].text == "Summary of the earlier conversation.")
    #expect(entries[1].kind == nil)
  }

  @Test func queuedHumanMessagesAreShownAndOtherQueuedTrafficIsNot() {
    let lines = [
      Self.queued("q1", prompt: "Also update the docs", origin: ["kind": "human"]),
      Self.queued("q2", prompt: "Background task finished", origin: ["kind": "task-notification"]),
      Self.queued("q3", prompt: "Hello from another session", origin: ["kind": "peer", "from": "uds:/tmp/x.sock"]),
      Self.queued("q4", prompt: "reminder", origin: ["kind": "human"], isMeta: true),
      Self.queued("q5", prompt: [["type": "text", "text": "Use the list form"]], origin: ["kind": "human"]),
    ].joined(separator: "\n")
    let entries = ClaudeParsers.transcript(Data(lines.utf8), limit: 10)
    #expect(entries.map(\.text) == ["Also update the docs", "Hello from another session", "Use the list form"])
    #expect(entries.map(\.role) == [.user, .system, .user])
    // Claude has read a `queued_command` (TAM-184): only what still waits in its queue stays `.queued`.
    #expect(entries.map(\.kind) == [nil, .peerMessage, nil])
  }

  @Test func aQueuedMessageThatLaterArrivesAsAUserMessageIsShownOnce() {
    let lines = [
      Self.queued("q1", prompt: "Also update the docs", origin: ["kind": "human"]),
      JSONLine.claudeLine("assistant", "a1", content: "Done with the tests."),
      JSONLine.claudeLine("user", "u1", content: "Also update the docs"),
    ].joined(separator: "\n")
    let entries = ClaudeParsers.transcript(Data(lines.utf8), limit: 10)
    #expect(entries.map(\.text) == ["Also update the docs", "Done with the tests."])
    #expect(entries.first?.kind == nil)
  }

  @Test func latePhotoDeliveryKeepsItsOriginalQueuePosition() {
    let photo = "[Image #84]First photo"
    let lines = [
      Self.queued("q1", prompt: photo, origin: ["kind": "human"]),
      Self.queued(
        "q2", prompt: "Later text", origin: ["kind": "human"], timestamp: "2026-11-27T10:00:15.500Z"
      ),
      JSONLine.claudeLine("user", "u2", content: "Later text"),
      JSONLine.claudeLine("user", "u1", content: photo),
    ]
    let pending = ClaudeParsers.transcript(Data(lines.prefix(3).joined(separator: "\n").utf8), limit: 10)
    #expect(pending.map(\.text) == [photo, "Later text"])
    let replay = ClaudeParsers.transcript(Data(lines.joined(separator: "\n").utf8), limit: 10)
    #expect(replay.map(\.text) == [photo, "Later text"])
    #expect(replay.map(\.kind) == [nil, nil])
    #expect(replay.map(\.id) == pending.map(\.id))
    #expect(replay[0].timestamp == ISODate.parse("2026-11-27T10:00:05.000Z"))
    #expect(replay[1].timestamp == ISODate.parse("2026-11-27T10:00:15.500Z"))
    #expect(replay.map(\.timestamp) == pending.map(\.timestamp))
  }

  @Test func entriesAreCapped() {
    let long = String(repeating: "x", count: WireLimits.maxTextCharacters + 50)
    let data = Data(JSONLine.claudeLine("user", "u", content: long).utf8)
    let entries = ClaudeParsers.transcript(data, limit: 5)
    #expect(entries.first?.text.count == WireLimits.maxTextCharacters)
  }

  @Test func titlePrecedence() {
    let lines = [
      JSONLine.claudeLine("user", "u1", content: "First prompt"),
      JSONLine.line(["type": "ai-title", "aiTitle": "AI title"]),
      JSONLine.claudeLine("assistant", "a1", content: [["type": "text", "text": "Done."]]),
    ]
    var titles = ClaudeParsers.titles(Data(lines.joined(separator: "\n").utf8))
    #expect(titles.aiTitle == "AI title")
    #expect(titles.customTitle == nil)
    #expect(titles.firstPrompt == "First prompt")
    #expect(titles.lastAssistant == "Done.")
    let withCustom = lines + [JSONLine.line(["type": "custom-title", "customTitle": "Mine"])]
    titles = ClaudeParsers.titles(Data(withCustom.joined(separator: "\n").utf8))
    #expect(titles.customTitle == "Mine")
  }

  @Test func projectSlug() {
    #expect(ClaudeParsers.projectSlug(cwd: "/Users/example/my.repo/.claude/worktrees/a_b") ==
      "-Users-example-my-repo--claude-worktrees-a-b")
  }
}

@Suite(.timeLimit(.minutes(5)))
struct ClaudeEnricherTests {
  /// A fixture `~/.claude`: state file for pid 4242, transcript under the cwd's slug.
  func makeBase(_ temp: TempDirectory) throws -> URL {
    let base = temp.url.appending(path: "claude")
    let cwd = "/Users/example/repo"
    let session: [String: Any] = [
      "pid": 4242, "sessionId": "11111111-2222-4333-8444-555555555555", "cwd": cwd, "status": "busy",
      "name": "derived name", "startedAt": 1_795_800_000_000, "updatedAt": 1_795_800_100_000,
      "statusUpdatedAt": 1_795_800_100_000,
    ]
    _ = try temp.write("claude/sessions/4242.json", JSONTest.data(session))
    var transcript = try Fixture.text("real/claude/transcript.jsonl")
    transcript += JSONTest.line(["type": "ai-title", "aiTitle": "Readable title"]) + "\n"
    let slug = ClaudeParsers.projectSlug(cwd: cwd)
    _ = try temp.write("claude/projects/\(slug)/11111111-2222-4333-8444-555555555555.jsonl", transcript)
    return base
  }

  @Test func fallsBackToStateFilesWhenAgentsCommandFails() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let runner = FakeCommandRunner { _ in CommandResult(status: 1, stdout: Data()) }
    let enricher = try ClaudeCodeEnricher(
      configuration: .init(baseDirectory: makeBase(temp), claudeExecutable: "/fake/claude"),
      runner: runner
    )
    let result = await enricher.enrich(pids: [4242, 999])
    let enrichment = try #require(result[4242])
    #expect(result[999] == nil)
    #expect(enrichment.state == .working)
    #expect(enrichment.statusSource == .stateFile)
    // custom-title (from the real fixture) wins over ai-title and the session name.
    #expect(enrichment.title?.hasPrefix("customTitle placeholder") == true)
    #expect(enrichment.transcriptPath?.hasSuffix("11111111-2222-4333-8444-555555555555.jsonl") == true)
    #expect(runner.requests("claude", ["agents", "--json"]).count == 1)
    let entries = try await enricher.transcript(path: #require(enrichment.transcriptPath), limit: 5)
    #expect(entries.count == 5)
  }

  @Test func usesAgentsCommandAsPrimaryStatus() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let listed: [[String: Any]] = [[
      "pid": 4242, "sessionId": "11111111-2222-4333-8444-555555555555", "cwd": "/Users/example/repo",
      "kind": "interactive", "name": "n", "startedAt": 1_795_800_000_000, "status": "waiting",
      "waitingFor": "permission",
    ]]
    let listedData = JSONTest.data(listed)
    let runner = FakeCommandRunner { request in
      request.arguments == ["agents", "--json"] ? CommandResult(status: 0, stdout: listedData) : nil
    }
    let enricher = try ClaudeCodeEnricher(
      configuration: .init(baseDirectory: makeBase(temp), claudeExecutable: "/fake/claude"),
      runner: runner
    )
    let enrichment = try #require(await enricher.enrich(pids: [4242])[4242])
    #expect(enrichment.state == .needsYou(reason: .permission))
    // The listed approval survives a state file from a different status.
    #expect(enrichment.updatedAt != nil)
  }

  @Test func idleDuplicateResumeTabDoesNotBorrowActivePeerTranscriptActivity() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let base = try makeBase(temp)
    let sharedID = "11111111-2222-4333-8444-555555555555"
    let idleUpdatedMs: Int64 = 1_795_700_000_000
    let idleSession: [String: Any] = [
      "pid": 5252, "sessionId": sharedID, "cwd": "/Users/example/repo", "status": "idle",
      "name": "derived name", "startedAt": 1_795_600_000_000, "updatedAt": idleUpdatedMs,
      "statusUpdatedAt": idleUpdatedMs,
    ]
    _ = try temp.write("claude/sessions/5252.json", JSONTest.data(idleSession))
    let runner = FakeCommandRunner { _ in CommandResult(status: 1, stdout: Data()) }
    let enricher = ClaudeCodeEnricher(
      configuration: .init(baseDirectory: base, claudeExecutable: "/fake/claude"),
      runner: runner
    )
    let result = await enricher.enrich(pids: [4242, 5252])
    let active = try #require(result[4242])
    let idle = try #require(result[5252])
    #expect(active.state == .working)
    #expect(idle.state == .idle)
    #expect(idle.activityLine == nil)
    #expect(idle.lastActivityAt == Date(timeIntervalSince1970: Double(idleUpdatedMs) / 1000))
    #expect(idle.updatedAt == Date(timeIntervalSince1970: Double(idleUpdatedMs) / 1000))
    if let activeAt = active.lastActivityAt, let idleAt = idle.lastActivityAt {
      #expect(activeAt > idleAt)
    }
  }
}
