import Foundation
@testable import TamokProtocol
import Testing

/// Streaming reply text (TAM-44): `ServerFrame.streamingText`, sent on a session subscription. In its own file
/// and fixture so other protocol additions do not touch it.
@Suite(.timeLimit(.minutes(5)))
struct StreamingTextFixtureTests {
  static let frame = ServerFrame.streamingText(StreamingText(
    sessionId: "zmx:supa-0001",
    text: "Here is the plan.\n\nFirst, read the screen",
    source: .hook,
    complete: false,
    truncated: false,
    updatedAt: GoldenFixtureTests.sampleDate
  ))

  @Test func streamingTextMatchesGoldenFileAndHasNoSeq() throws {
    try GoldenFixture.assert(Self.frame, file: "server-streaming-text.v1.json")
    #expect(Self.frame.seq == nil)
  }

  @Test func anUnknownSourceDecodesAsUnknown() throws {
    let json = Data((#"{"sessionId":"s","text":"x","source":"app-server","complete":false,"#
        + #""truncated":false,"updatedAt":"2026-11-28T10:00:00Z"}"#).utf8)
    let decoded = try WireCoding.decoder().decode(StreamingText.self, from: json)
    #expect(decoded.source == .unknown)
  }

  @Test func theInitCapsTheTextAndKeepsItsEnd() {
    let long = String(repeating: "a", count: StreamingText.maxCharacters) + "THE END"
    let capped = StreamingText(
      sessionId: "s",
      text: long,
      source: .hook,
      complete: false,
      truncated: false,
      updatedAt: GoldenFixtureTests.sampleDate
    )
    #expect(capped.text.count == StreamingText.maxCharacters)
    #expect(capped.text.hasSuffix("THE END"))
    #expect(capped.truncated)
  }
}
