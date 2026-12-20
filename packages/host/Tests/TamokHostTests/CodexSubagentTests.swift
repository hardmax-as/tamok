import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Codex multi-agent subagents (TAM-47) against a scrubbed real subagent rollout from codex-cli 0.169
/// (docs/versions/2026-11-28-codex-subagents.md).
@Suite(.timeLimit(.minutes(5)))
struct CodexSubagentTests {
  static let parentID = "019d0000-0000-7000-8000-00000000000a"
  static let doneID = "019d0000-0000-7000-8000-00000000000b"
  static let runningID = "019d0000-0000-7000-8000-00000000000c"
  static let cwd = "/Users/example/codex-repo"

  @Test func realSubagentRolloutKeepsItsParentLink() throws {
    let lines = try Fixture.lines("real/codex/subagent-rollout.jsonl")
    let payload = try #require(lines.first?["payload"] as? [String: Any])
    let parent = try #require(try Fixture.lines("real/codex/subagent-parent-head.jsonl")
      .first?["payload"] as? [String: Any])
    #expect(payload["parent_thread_id"] as? String == parent["id"] as? String, "session_meta lost parent_thread_id")
    #expect(payload["thread_source"] as? String == "subagent")
    let spawn = (payload["source"] as? [String: Any])?["subagent"] as? [String: Any]
    let thread = spawn?["thread_spawn"] as? [String: Any]
    #expect(thread?["parent_thread_id"] as? String == parent["id"] as? String, "source.subagent.thread_spawn moved")
    #expect(payload["agent_nickname"] is String, "session_meta lost agent_nickname")
    #expect(payload["agent_path"] is String, "session_meta lost agent_path")
    #expect(parent["parent_thread_id"] == nil, "an ordinary thread has no parent")

    let firstLine = try #require(try Fixture.text("real/codex/subagent-rollout.jsonl").split(separator: "\n").first)
    let meta = try #require(CodexParsers.sessionMeta(Data(firstLine.utf8)))
    #expect(meta.parentThreadID == parent["id"] as? String)
    #expect(meta.nickname?.hasPrefix("agent_nickname placeholder") == true)
    #expect(meta.agentPath != nil)
    let status = try CodexParsers.turnStatus(Fixture.data("real/codex/subagent-rollout.jsonl"))
    #expect(status.inTurn == false)
    #expect(status.lastEnd == "task_complete")
  }

  @Test func statusMapsTurnEvents() {
    #expect(CodexParsers.subagentStatus(.init(inTurn: true, lastEventAt: nil, lastEnd: nil)) == .running)
    #expect(CodexParsers.subagentStatus(.init(inTurn: false, lastEventAt: nil, lastEnd: "task_complete")) == .done)
    #expect(CodexParsers.subagentStatus(.init(inTurn: false, lastEventAt: nil, lastEnd: "turn_aborted")) == .stopped)
    #expect(CodexParsers.subagentStatus(.init(inTurn: nil, lastEventAt: nil, lastEnd: nil)) == .unknown)
  }

  @Test func titleIsNicknameAndTaskName() {
    #expect(CodexParsers
      .subagentTitle(nickname: "Boole", agentPath: "/root/l3_runtime_finish") == "Boole · l3_runtime_finish")
    #expect(CodexParsers.subagentTitle(nickname: "Popper", agentPath: nil) == "Popper")
    #expect(CodexParsers.subagentTitle(nickname: nil, agentPath: nil) == "Subagent")
  }

  /// A fixture `~/.codex`: the parent rollout, a finished subagent written after it (same cwd, newer, so the old
  /// cwd rule would have picked it) and a running one.
  func makeBase(_ temp: TempDirectory, start: Date) throws -> URL {
    func meta(_ id: String, parent: String?, nickname: String? = nil) -> String {
      var payload: [String: Any] = ["id": id, "cwd": Self.cwd, "timestamp": "2026-11-27T10:00:00Z", "source": "cli"]
      if let parent {
        payload["parent_thread_id"] = parent
        payload["agent_nickname"] = nickname ?? "Boole"
        payload["agent_path"] = "/root/review_parser"
        payload["source"] = ["subagent": ["thread_spawn": ["parent_thread_id": parent, "depth": 1]]]
      }
      return JSONTest.line(["type": "session_meta", "timestamp": "2026-11-27T10:00:00Z", "payload": payload])
    }
    let real = try Fixture.text("real/codex/subagent-rollout.jsonl").split(separator: "\n").dropFirst()
      .joined(separator: "\n")
    let directory = "codex/sessions/2026/11/27"
    _ = try temp.write(
      "\(directory)/rollout-2026-11-27T10-00-00-\(Self.parentID).jsonl",
      meta(Self.parentID, parent: nil) + "\n",
      modified: start.addingTimeInterval(60)
    )
    _ = try temp.write(
      "\(directory)/rollout-2026-11-27T10-01-00-\(Self.doneID).jsonl",
      meta(Self.doneID, parent: Self.parentID) + "\n" + real + "\n",
      modified: start.addingTimeInterval(120)
    )
    let running = [
      meta(Self.runningID, parent: Self.parentID, nickname: "Popper"),
      JSONTest.line(["type": "event_msg", "timestamp": "2026-11-27T10:02:00Z", "payload": ["type": "task_started"]]),
      JSONTest.line(["type": "response_item", "timestamp": "2026-11-27T10:02:05Z", "payload": [
        "type": "function_call", "name": "exec_command", "call_id": "c1", "arguments": #"{"cmd":"swift build"}"#,
      ]]),
    ].joined(separator: "\n") + "\n"
    _ = try temp.write(
      "\(directory)/rollout-2026-11-27T10-02-00-\(Self.runningID).jsonl", running,
      modified: start.addingTimeInterval(180)
    )
    return temp.url.appending(path: "codex")
  }

  @Test func subagentRolloutIsNeverTheParentsRollout() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let start = Date().addingTimeInterval(-600)
    let enricher = try CodexEnricher(configuration: .init(baseDirectory: makeBase(temp, start: start)))
    let result = await enricher.enrich(processes: [CodexProcess(pid: 7, cwd: Self.cwd, startedAt: start)])
    let match = try #require(result[7])
    #expect(match.agentSessionID == Self.parentID, "the parent process must get the parent's rollout")

    let subagents = try #require(match.subagents)
    let byID = Dictionary(uniqueKeysWithValues: subagents.map { ($0.id, $0) })
    #expect(byID[Self.doneID]?.status == .done)
    #expect(byID[Self.doneID]?.title == "Boole · review_parser")
    #expect(byID[Self.runningID]?.status == .running)
    #expect(byID[Self.runningID]?.activityLine == "$ swift build")
    #expect(byID[Self.runningID]?.startedAt == ISODate.parse("2026-11-27T10:00:00Z"))

    let entries = try #require(await enricher.subagentTranscript(
      parentThreadID: Self.parentID,
      threadID: Self.runningID,
      limit: 10
    ))
    #expect(entries.last?.toolName == "exec_command")
    #expect(
      await enricher.subagentTranscript(parentThreadID: Self.doneID, threadID: Self.runningID, limit: 10) == nil,
      "a thread is read only through its own parent"
    )
    #expect(await enricher.subagents(threadID: Self.parentID).count == 2, "herdr panes look subagents up by thread id")
  }
}
