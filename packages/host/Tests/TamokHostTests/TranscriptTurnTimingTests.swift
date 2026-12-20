import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct TranscriptTurnTimingTests {
  @Test func realClaudeDurationBelongsToTheLastAnswer() throws {
    let data = try Fixture.data("real/claude/idle-tail.jsonl")
    let entries = ClaudeParsers.transcript(data, limit: 100)
    #expect(entries.compactMap(\.turnDurationMs) == [270_500])
    #expect(entries.last?.role == .assistant)
    #expect(entries.last?.timestamp == ISODate.parse("2026-11-24T11:07:27.180Z"))
    #expect(entries.last?.turnDurationMs == 270_500)
  }

  @Test func realCodexCompletionSurvivesATruncatedTranscript() throws {
    let data = try Fixture.data("real/codex/rollout.jsonl")
    let entries = CodexParsers.transcript(data, limit: 100)
    #expect(entries.compactMap(\.turnDurationMs) == [825_126])
    let latest = CodexParsers.transcript(data, limit: 1)
    #expect(latest.first?.turnDurationMs == 825_126)
    #expect(latest.first?.timestamp == ISODate.parse("2026-11-27T06:46:08.310Z"))
  }

  @Test func aSidechainOrANewPromptCannotFinishAnEarlierClaudeAnswer() {
    let lines = [
      JSONTest.claudeLine("assistant", "answer", content: "Still working"),
      JSONTest.line(["type": "system", "subtype": "turn_duration", "durationMs": 50000, "isSidechain": true]),
      JSONTest.claudeLine("user", "user", content: "Next question"),
      JSONTest.line(["type": "system", "subtype": "turn_duration", "durationMs": 10000]),
    ]
    let entries = ClaudeParsers.transcript(Data(lines.joined(separator: "\n").utf8), limit: 100)
    #expect(entries.map(\.id) == ["answer", "user"])
    #expect(entries.allSatisfy { $0.turnDurationMs == nil })
  }

  @Test func aMismatchedOrEmptyCodexTurnCannotFinishAnEarlierAnswer() {
    let payloads: [(String, [String: Any])] = [
      ("event_msg", ["type": "turn_started", "turn_id": "one"]),
      ("response_item", ["type": "message", "role": "assistant", "content": "Answer"]),
      ("event_msg", ["type": "task_complete", "turn_id": "two", "duration_ms": 11111]),
      ("event_msg", ["type": "turn_aborted", "turn_id": "one"]),
      ("event_msg", ["type": "task_started", "turn_id": "three"]),
      ("event_msg", ["type": "task_complete", "turn_id": "three", "duration_ms": 22222]),
    ]
    let lines = payloads.map { JSONTest.line(["type": $0.0, "payload": $0.1]) }
    let entries = CodexParsers.transcript(Data(lines.joined(separator: "\n").utf8), limit: 100)
    #expect(entries.count == 1)
    #expect(entries.first?.turnDurationMs == nil)
  }
}
