import Foundation
@testable import TamokProtocol
import Testing

/// "Load earlier" (TAM-179): the request and the page are wire contracts of their own.
@Suite(.timeLimit(.minutes(5)))
struct TranscriptPageFixtureTests {
  static let request = ClientFrame.readTranscriptPage(requestId: "r-41", sessionId: "zmx:supa-0001", before: "u2:0")

  static let page = ServerFrame.transcriptPage(TranscriptPage(
    requestId: "r-41",
    sessionId: "zmx:supa-0001",
    before: "u2:0",
    entries: [
      TranscriptEntry(
        id: "u1",
        role: .user,
        text: "Why does the login loop?",
        timestamp: GoldenFixtureTests.sampleDate
      ),
      TranscriptEntry(id: "a1:0", role: .assistant, text: "The redirect drops the session cookie."),
    ],
    hasEarlier: true
  ))

  @Test func theRequestMatchesItsGoldenFile() throws {
    try GoldenFixture.assert(Self.request, file: "client-read-transcript-page.v1.json")
  }

  @Test func thePageMatchesItsGoldenFileAndHasNoSeq() throws {
    try GoldenFixture.assert(Self.page, file: "server-transcript-page.v1.json")
    #expect(Self.page.seq == nil)
  }

  @Test func aRequestWithoutBeforeAsksForTheNewestPage() throws {
    let json = Data(#"{"readTranscriptPage":{"requestId":"r","sessionId":"s"}}"#.utf8)
    let frame = try WireCoding.decoder().decode(ClientFrame.self, from: json)
    #expect(frame == .readTranscriptPage(requestId: "r", sessionId: "s", before: nil))
  }

  @Test func theCapabilityHasItsOwnBit() {
    let known: [SessionCapabilities] = [
      .readScreen, .readTranscript, .sendText, .sendKeys, .answerPermission, .resize, .readTerminalHistory, .liveDraft,
    ]
    #expect(known.allSatisfy { $0.isDisjoint(with: .readTranscriptPages) })
  }
}
