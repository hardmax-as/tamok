import Foundation
@testable import TamokProtocol
import Testing

/// `ServerFrame.transcriptUnavailable` (TAM-179): the host says why a subscription's transcript cannot be sent
/// instead of leaving the app on "Loading transcript…".
@Suite(.timeLimit(.minutes(5)))
struct TranscriptUnavailableFixtureTests {
  static let frame = ServerFrame.transcriptUnavailable(TranscriptUnavailable(
    sessionId: "zmx:supa-0001",
    error: WireError(code: .adapterFailed, message: "The host could not read this conversation. It keeps trying.")
  ))

  @Test func matchesGoldenFileAndHasNoSeq() throws {
    try GoldenFixture.assert(Self.frame, file: "server-transcript-unavailable.v1.json")
    #expect(Self.frame.seq == nil)
  }

  @Test func anOlderAppSkipsItAsAnUnknownFrame() throws {
    // The frame's key is new, so a decoder without the case fails on it and the app skips the frame.
    let data = try WireCoding.wireEncoder().encode(Self.frame)
    let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(object.keys.sorted() == ["transcriptUnavailable"])
  }
}
