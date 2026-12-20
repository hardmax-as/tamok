import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// A long Claude conversation (TAM-179), generated with the shape of the one that stalled on the phone and no
/// real content: 16 MB, newer line kinds with lines over 256 KB, large tool output, screenshots, long and
/// heavy text, one corrupt line and one entry of the wrong shape. The newest messages must arrive, in frames
/// that each fit the frame limit.
@Suite(.timeLimit(.minutes(5)))
struct LongTranscriptTests {
  static func line(_ object: [String: Any]) throws -> String {
    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    return try #require(String(bytes: data, encoding: .utf8))
  }

  static func message(_ type: String, _ uuid: String, _ content: Any) -> [String: Any] {
    let body: [String: Any] = ["role": type, "content": content]
    return ["type": type, "uuid": uuid, "timestamp": "2026-12-05T09:04:00.000Z", "message": body]
  }

  /// One turn: a question, a tool call with 64 KB of output, a screenshot, a long answer, and the newer
  /// bookkeeping lines the parser skips.
  static func turn(_ index: Int) throws -> [String] {
    let call = "call-\(index)"
    let screenshot = "shot-\(index)"
    let output = String(repeating: "row \(index) | 72 bpm | 9 812 steps\n", count: 1800)
    let image: [String: Any] = [
      "type": "image", "source": ["type": "base64", "media_type": "image/png", "data": "iVBORw0K"],
    ]
    return try [
      line(message("user", "u\(index)", "Question \(index)?")),
      line(["type": "api-request-blob", "uuid": "blob\(index)", "blob": String(repeating: "b", count: 300_000)]),
      line(message("assistant", "t\(index)", [["type": "thinking", "thinking": "…"]])),
      line(message("assistant", "a\(index)", [
        ["type": "tool_use", "id": call, "name": "Bash", "input": ["command": "summarise \(index)"]],
        ["type": "tool_use", "id": screenshot, "name": "Screenshot", "input": [:]],
      ])),
      line(message("user", "r\(index)", [
        ["type": "tool_result", "tool_use_id": call, "content": output],
        ["type": "tool_result", "tool_use_id": screenshot, "content": [image]],
      ])),
      line(message(
        "assistant",
        "x\(index)",
        [["type": "text", "text": String(repeating: "Svar på æøå. ", count: 1500)]]
      )),
      line(["type": "data-flow-records", "uuid": "d\(index)", "records": Array(repeating: "r", count: 50)]),
    ]
  }

  static func writeTranscript(to url: URL) throws -> Int {
    var lines: [String] = []
    var bytes = 0
    var index = 0
    while bytes < 16 * 1024 * 1024 {
      for line in try turn(index) {
        lines.append(line)
        bytes += line.utf8.count + 1
      }
      index += 1
    }
    let heavy = "e" + String(repeating: "\u{0301}", count: 40)
    lines.append("{\"type\":\"assistant\",\"uuid\":\"corrupt\",\"message\":{") // cut off mid-line
    try lines.append(line(message("assistant", "wrongShape", 42)))
    try lines.append(line(message("user", "newest-question", "Newest question")))
    try lines.append(line(message(
      "assistant",
      "heavy",
      [["type": "text", "text": String(repeating: heavy, count: 20000)]]
    )))
    try lines.append(line(message("assistant", "newest-answer", [["type": "text", "text": "Newest answer"]])))
    try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    return bytes
  }

  @Test func theNewestMessagesArriveInFramesWithinTheLimit() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let file = temp.url.appending(path: "long.jsonl")
    #expect(try Self.writeTranscript(to: file) >= 16 * 1024 * 1024)
    let enricher = ClaudeCodeEnricher(
      configuration: .init(baseDirectory: temp.url, claudeExecutable: nil),
      runner: FakeCommandRunner { _ in .ok("") }
    )
    let parsed = await enricher.transcript(path: file.path, limit: ClientConnection.transcriptLimit)
    #expect(parsed.last.map(\.id) == "newest-answer:0", "one corrupt or wrongly shaped line does not stop the rest")
    #expect(parsed.contains { $0.id == "newest-question" })

    let source = ScriptedTranscriptSource(.entries(parsed))
    let registry = SessionRegistry()
    await registry.register(source)
    await registry.refreshAll()
    let read = await TranscriptStream.read("scripted:s", registry: registry, attachments: nil, previous: nil)
    guard case let .update(_, batch, true) = read else {
      Issue.record("Expected a replace")
      return
    }
    let frames = SubscriptionStreams.transcriptFrames("scripted:s", batch, replace: true)
    var delivered: [String] = []
    for frame in frames {
      let text = try #require(ClientConnection.encode(frame))
      #expect(text.utf8.count <= WireLimits.maxFrameBytes)
      #expect(try WireCoding.decoder().decode(ServerFrame.self, from: Data(text.utf8)) == frame)
      guard case let .transcript(_, entries, _) = frame else { continue }
      delivered += entries.map(\.id)
    }
    #expect(delivered.suffix(3) == ["newest-question", "heavy:0", "newest-answer:0"])
    let total = frames.reduce(0) { $0 + TranscriptFrameBudget.encodedSize($1) }
    #expect(total <= SubscriptionStreams.maxBatchBytes + frames.count * 128)
  }
}
