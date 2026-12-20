import Foundation
@testable import TamokHost
import TamokProtocol

enum PiConformance {
  static let wireID = "pi:d2af788886a80739ca23b7d123da9249"

  static func world(withHistory: Bool) throws -> ConformanceWorld {
    let temp = try TempDirectory()
    if withHistory {
      _ = try temp.write("hello.jsonl", Fixture.data("synthetic/pi/hello.jsonl"))
    }
    let status = try PiStatusFixture(temp)
    if withHistory {
      try status.publish("agent_start", prompt: "input")
    }
    return ConformanceWorld(
      source: PiSessionSource(directory: { .init(temp.url.path) }, status: { status.directory }),
      expected: withHistory ? [
        ExpectedSession(
          id: wireID,
          agent: "pi",
          state: .needsYou(reason: .question),
          statusSource: .hook,
          target: "history",
          capabilities: [.readTranscript]
        ),
      ] : [], received: { [] }, calls: { [] }, probesWhenNotRunning: [],
      cleanup: { try? status.writer.close(); temp.cleanup() }
    )
  }
}
