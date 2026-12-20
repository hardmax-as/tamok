import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Contract tests against a scrubbed real rollout (codex-cli 0.169/0.172).
@Suite(.timeLimit(.minutes(5)))
struct CodexFormatContractTests {
  @Test func rolloutStartsWithSessionMeta() throws {
    let lines = try Fixture.lines("real/codex/rollout.jsonl")
    let meta = try #require(lines.first)
    #expect(meta["type"] as? String == "session_meta", "rollout line 1 is no longer session_meta")
    let payload = try #require(meta["payload"] as? [String: Any])
    for key in ["id", "cwd", "timestamp"] {
      #expect(payload[key] is String, "session_meta.payload lost \(key)")
    }
    let firstLine = try #require(try Fixture.text("real/codex/rollout.jsonl").split(separator: "\n").first)
    #expect(CodexParsers.sessionMeta(Data(firstLine.utf8)) != nil)
  }

  @Test func rolloutKeepsMessagesToolCallsAndTurnEvents() throws {
    let lines = try Fixture.lines("real/codex/rollout.jsonl")
    let items = lines.filter { $0["type"] as? String == "response_item" }.compactMap { $0["payload"] as? [String: Any] }
    let messages = items.filter { $0["type"] as? String == "message" }
    #expect(messages.contains { $0["role"] as? String == "assistant" })
    #expect(messages.contains { $0["role"] as? String == "user" })
    for message in messages {
      let content = try #require(message["content"] as? [[String: Any]], "message lost content[]")
      #expect(content.allSatisfy { $0["type"] is String && $0["text"] is String })
    }
    let calls = items.filter { ["custom_tool_call", "function_call"].contains($0["type"] as? String ?? "") }
    #expect(!calls.isEmpty)
    #expect(calls.allSatisfy { $0["name"] is String }, "tool call lost name")
    let events = lines.filter { $0["type"] as? String == "event_msg" }
      .compactMap { ($0["payload"] as? [String: Any])?["type"] as? String }
    #expect(events.contains("task_started"), "event_msg task_started is gone")
    #expect(events.contains("task_complete"), "event_msg task_complete is gone")
  }

  @Test func sessionIndexKeepsIdAndThreadName() throws {
    let lines = try Fixture.lines("real/codex/session_index.jsonl")
    #expect(!lines.isEmpty)
    for line in lines {
      #expect(line["id"] is String && line["thread_name"] is String && line["updated_at"] is String)
    }
    #expect(try CodexParsers.index(Fixture.data("real/codex/session_index.jsonl")).count == lines.count)
  }

  @Test func realRolloutParses() throws {
    let data = try Fixture.data("real/codex/rollout.jsonl")
    let entries = CodexParsers.transcript(data, limit: 100)
    #expect(entries.contains { $0.role == .assistant })
    #expect(entries.contains { $0.role == .tool && $0.toolName != nil })
    #expect(!entries.contains { $0.role == .system })
    #expect(CodexParsers.turnStatus(data).inTurn == false)
  }
}

@Suite(.timeLimit(.minutes(5)))
struct CodexParserTests {
  func event(_ type: String, at time: String = "2026-11-27T10:00:00.000Z") -> String {
    JSONTest.line(["timestamp": time, "type": "event_msg", "payload": ["type": type]])
  }

  @Test func turnStatusFollowsTheNewestBoundary() {
    let started = [event("task_started"), event("token_count")].joined(separator: "\n")
    #expect(CodexParsers.turnStatus(Data(started.utf8)).inTurn == true)
    let finished = [event("task_started"), event("task_complete", at: "2026-11-27T10:01:00Z")].joined(separator: "\n")
    let status = CodexParsers.turnStatus(Data(finished.utf8))
    #expect(status.inTurn == false)
    #expect(status.lastEventAt == ISODate.parse("2026-11-27T10:01:00Z"))
    let aborted = [event("task_started"), event("turn_aborted")].joined(separator: "\n")
    #expect(CodexParsers.turnStatus(Data(aborted.utf8)).inTurn == false)
    let legacy = [event("agent_message"), event("user_message")].joined(separator: "\n")
    #expect(CodexParsers.turnStatus(Data(legacy.utf8)).inTurn == true)
    #expect(CodexParsers.turnStatus(Data()).inTurn == nil)
  }

  @Test func transcriptSkipsDeveloperAndSystemText() {
    let lines = [
      JSONTest.line(["type": "response_item", "payload": [
        "type": "message", "role": "developer", "content": [["type": "input_text", "text": "rules"]],
      ]]),
      JSONTest.line(["type": "response_item", "payload": [
        "type": "message", "role": "user", "content": [["type": "input_text", "text": "<environment_context>"]],
      ]]),
      JSONTest.line(["type": "response_item", "payload": [
        "type": "message", "role": "user", "id": "m1", "content": [["type": "input_text", "text": "Add tests"]],
      ]]),
      JSONTest.line(["type": "response_item", "payload": [
        "type": "function_call", "name": "exec_command", "call_id": "c1", "arguments": "{\"cmd\":\"swift test\"}",
      ]]),
      JSONTest.line(["type": "response_item", "payload": ["type": "function_call_output", "output": "secret"]]),
    ].joined(separator: "\n")
    let entries = CodexParsers.transcript(Data(lines.utf8), limit: 10)
    #expect(entries.map(\.role) == [.user, .tool])
    #expect(entries[0].text == "Add tests")
    #expect(entries[1].toolName == "exec_command")
    #expect(entries[1].text == "swift test")
  }

  @Test func threadIDFromFileName() {
    let name = "rollout-2026-11-27T15-12-08-019d6a2b-1c2d-7e3f-8a9b-0c1d2e3f4a5b.jsonl"
    #expect(CodexParsers.threadID(fromRolloutName: name) == "019d6a2b-1c2d-7e3f-8a9b-0c1d2e3f4a5b")
    #expect(CodexParsers.threadID(fromRolloutName: "notes.jsonl") == nil)
  }
}

@Suite(.timeLimit(.minutes(5)))
struct CodexEnricherTests {
  /// A fixture `~/.codex` with two rollouts in the same cwd; the newer one belongs to the process.
  func makeBase(_ temp: TempDirectory, start: Date) throws -> URL {
    var lines = try Fixture.text("real/codex/rollout.jsonl").split(separator: "\n").map(String.init)
    let newID = "019d0000-0000-7000-8000-000000000002"
    let oldID = "019d0000-0000-7000-8000-000000000001"
    func meta(_ id: String) -> String {
      JSONTest.line(["type": "session_meta", "timestamp": "2026-11-27T10:00:00Z", "payload": [
        "id": id, "cwd": "/Users/example/codex-repo", "timestamp": "2026-11-27T10:00:00Z",
      ]])
    }
    lines[0] = meta(newID)
    let rollout = lines.joined(separator: "\n") + "\n"
    let directory = "codex/sessions/2026/11/27"
    let newPath = "\(directory)/rollout-2026-11-27T10-00-00-\(newID).jsonl"
    let oldPath = "\(directory)/rollout-2026-11-27T09-00-00-\(oldID).jsonl"
    _ = try temp.write(newPath, rollout, modified: start.addingTimeInterval(300))
    _ = try temp.write(oldPath, meta(oldID) + "\n", modified: start.addingTimeInterval(-3600))
    let index = [
      JSONTest.line(["id": newID, "thread_name": "Old name", "updated_at": "2026-11-27T10:00:00Z"]),
      JSONTest.line(["id": newID, "thread_name": "Codex thread", "updated_at": "2026-11-27T10:05:00Z"]),
    ].joined(separator: "\n")
    _ = try temp.write("codex/session_index.jsonl", index + "\n")
    return temp.url.appending(path: "codex")
  }

  @Test func matchesTheRolloutByCwdAndStartTime() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let start = Date().addingTimeInterval(-600)
    let enricher = try CodexEnricher(configuration: .init(baseDirectory: makeBase(temp, start: start)))
    let processes = [
      CodexProcess(pid: 7, cwd: "/Users/example/codex-repo/", startedAt: start),
      CodexProcess(pid: 8, cwd: "/Users/example/elsewhere", startedAt: start),
    ]
    let result = await enricher.enrich(processes: processes)
    let match = try #require(result[7])
    #expect(match.agentSessionID == "019d0000-0000-7000-8000-000000000002")
    #expect(match.title == "Codex thread")
    #expect(match.state == .idle)
    #expect(match.statusSource == .stateFile)
    #expect(match.preview != nil)
    #expect(result[8]?.state == .unknown)
    #expect(result[8]?.statusSource == .heuristic)
    let entries = try await enricher.transcript(path: #require(match.transcriptPath), limit: 3)
    #expect(entries.count == 3)
    let byThread = await enricher.rolloutPath(threadID: "019d0000-0000-7000-8000-000000000002")
    #expect(byThread == match.transcriptPath)
  }
}
