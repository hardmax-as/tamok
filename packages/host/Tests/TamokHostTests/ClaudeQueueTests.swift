import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Messages waiting in Claude Code's queue (TAM-184), from the `queue-operation` rows Claude Code 2.1.337 wrote in a
/// throwaway session (docs/versions/2026-12-05-send-queued-now.md).
@Suite(.timeLimit(.minutes(5)))
struct ClaudeQueueTests {
  typealias JSONLine = JSONTest

  static func operation(_ name: String, _ time: String, content: String? = nil, extra: [String: Any] = [:]) -> String {
    var row: [String: Any] = ["type": "queue-operation", "operation": name, "timestamp": "2026-12-05T19:\(time)Z"]
    row["content"] = content
    return JSONLine.line(row.merging(extra) { $1 })
  }

  static func entries(_ lines: [String]) -> [TranscriptEntry] {
    ClaudeParsers.transcript(Data(lines.joined(separator: "\n").utf8), limit: 50)
  }

  @Test func aMessageWaitsFromEnqueueUntilTheTurnTakesIt() {
    let story = JSONLine.claudeLine("user", "u1", content: "Write a story")
    let enqueue = Self.operation("enqueue", "28:03.737", content: "Then say BANANA")
    let waiting = Self.entries([story, enqueue])
    #expect(waiting.map(\.text) == ["Write a story", "Then say BANANA"])
    #expect(waiting.last?.kind == .queued && waiting.last?.role == .user)
    #expect(waiting.last?.id == "queue:2026-12-05T19:28:03.737Z")
    #expect(Self.entries([story, enqueue]).last?.id == waiting.last?.id, "the id survives a re-read")

    let taken = Self.entries([
      story, enqueue, JSONLine.claudeLine("assistant", "a1", content: "The story."),
      Self.operation("dequeue", "28:52.517"), JSONLine.claudeLine("user", "u2", content: "Then say BANANA"),
    ])
    #expect(taken.map(\.text) == ["Write a story", "The story.", "Then say BANANA"])
    #expect(taken.allSatisfy { $0.kind == nil })
  }

  @Test func aMessageReadAtAToolResultIsAnOrdinaryUserMessage() {
    let rows = [
      JSONLine.claudeLine("user", "u1", content: "Poems, then echo"),
      Self.operation("enqueue", "29:21.816", content: "Also say MANGO"),
      Self.operation("remove", "29:29.243", content: "Also say MANGO", extra: ["reason": "absorbed_mid_turn"]),
      ClaudeParserTests.queued("q1", prompt: "Also say MANGO", origin: ["kind": "human"]),
    ]
    let entries = Self.entries(rows)
    #expect(entries.map(\.text) == ["Poems, then echo", "Also say MANGO"])
    #expect(entries.map(\.kind) == [nil, nil])
    #expect(entries.last?.id == "q1")
  }

  /// Claude Code 2.1.353 records a message pasted while it works with the paste wrapper, in the queue rows too. The
  /// phone finds its own message by the text, so every row must show it without the wrapper, and only once.
  @Test func aPastedMessageKeepsItsOwnTextFromTheQueueToTheTurn() {
    let text = "Run the parser tests\n\nThen update the notes"
    let pasted = "<pasted_content id=\"ab12\">\n\(text)\n</pasted_content id=\"ab12\">"
    let start = JSONLine.claudeLine("user", "u1", content: "Refactor the parser")
    let enqueue = Self.operation("enqueue", "29:21.816", content: pasted)
    let waiting = Self.entries([start, enqueue])
    #expect(waiting.map(\.text) == ["Refactor the parser", text])
    #expect(waiting.last?.kind == .queued && waiting.last?.role == .user)

    let read = Self.entries([
      start, enqueue,
      Self.operation("remove", "29:29.243", content: pasted, extra: ["reason": "absorbed_mid_turn"]),
      ClaudeParserTests.queued("q1", prompt: pasted, origin: ["kind": "human"]),
    ])
    #expect(read.map(\.text) == ["Refactor the parser", text])
    #expect(read.last?.kind == nil)

    let nextTurn = Self.entries([
      start, enqueue, Self.operation("dequeue", "29:40.000"), JSONLine.claudeLine("user", "u2", content: pasted),
    ])
    #expect(nextTurn.map(\.text) == ["Refactor the parser", text])
  }

  @Test func theQueueIsFirstInFirstOutAndRemoveFindsItsText() {
    let entries = Self.entries([
      Self.operation("enqueue", "30:00.000", content: "first"),
      Self.operation("enqueue", "30:00.000", content: "second"),
      Self.operation("enqueue", "30:01.000", content: "third"),
      Self.operation("remove", "30:02.000", content: "second", extra: ["reason": "dropped_by_hook"]),
      Self.operation("dequeue", "30:03.000"),
    ])
    #expect(entries.map(\.text) == ["third"])
    #expect(entries.first?.kind == .queued)
  }

  @Test func unmatchedRemovalPreservesKnownMessageAndMarksQueueIncomplete() throws {
    var queue = ClaudeQueue()
    let enqueued = queue.apply([
      "operation": "enqueue",
      "content": "waiting",
      "timestamp": String(repeating: "x", count: 300_000),
    ])
    let entry = try #require(enqueued)
    #expect(entry.id.utf8.count < 128 && entry.timestamp == nil)
    _ = queue.apply(["operation": "remove", "content": "outside the tail"])
    #expect(queue.hasUnknownPrefix && !queue.gone.contains(entry.id))
  }

  @Test func sameTimestampsGetDistinctIds() {
    let entries = Self.entries([
      Self.operation("enqueue", "30:00.000", content: "first"),
      Self.operation("enqueue", "30:00.000", content: "second"),
    ])
    #expect(entries.map(\.id) == ["queue:2026-12-05T19:30:00.000Z", "queue:2026-12-05T19:30:00.000Z-1"])
  }

  @Test func anUnknownOperationEndsEveryWait() {
    let entries = Self.entries([
      Self.operation("enqueue", "30:00.000", content: "first"),
      Self.operation("popAll", "30:01.000"),
      Self.operation("enqueue", "30:02.000", content: "later"),
    ])
    #expect(entries.map(\.text) == ["later"])
  }

  @Test func aDequeueWithNothingWaitingIsIgnored() {
    let entries = Self.entries([
      Self.operation("dequeue", "30:00.000"),
      Self.operation("enqueue", "30:01.000", content: "kept"),
    ])
    #expect(entries.map(\.text) == ["kept"])
  }
}
