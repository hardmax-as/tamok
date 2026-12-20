import Foundation
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct ToolResultFixtureTests {
  @Test(arguments: ["tool-entry.v1.json", "codex-tool-entry.v1.json"])
  func preservesOptionalToolResultOnTheWire(_ name: String) throws {
    let file = GoldenFixtureTests.fixtures.appending(path: name)
    let data = try Data(contentsOf: file)
    let entry = try WireCoding.decoder().decode(TranscriptEntry.self, from: data)
    let roundTrip = try WireCoding.wireEncoder().encode(entry)
    #expect(try JSONSerialization.jsonObject(with: data) as? NSDictionary
      == JSONSerialization.jsonObject(with: roundTrip) as? NSDictionary)
  }
}
