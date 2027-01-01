import Foundation
import TamokProtocol
import Testing

/// `SessionSummary.backgroundWork`: an idle agent whose background shells still run. Optional, so older apps ignore it.
@Suite(.timeLimit(.minutes(5)))
struct BackgroundWorkFixtureTests {
  @Test func idleSessionWithBackgroundShellsMatchesGoldenFixture() throws {
    var session = SessionSummary(
      id: "keeper:r-0000000001",
      title: "Background shells",
      agent: "claude",
      source: "keeper",
      cwd: "/Users/demo/dev/app",
      state: .idle,
      statusSource: .stateFile,
      updatedAt: GoldenFixtureTests.sampleDate,
      capabilities: [.sendText, .readScreen, .switchModel]
    )
    session.backgroundWork = true
    let url = GoldenFixtureTests.fixtures.appending(path: "session-background-work.v1.json")
    let encoded = try WireCoding.encoder().encode(session)
    if ProcessInfo.processInfo.environment["TAMOK_RECORD_FIXTURES"] == "1" {
      try encoded.write(to: url)
    }
    #expect(try encoded == Data(contentsOf: url))
    #expect(try WireCoding.decoder().decode(SessionSummary.self, from: encoded) == session)

    session.backgroundWork = nil
    let plain = try #require(String(data: WireCoding.encoder().encode(session), encoding: .utf8))
    #expect(!plain.contains("backgroundWork"))
  }
}
