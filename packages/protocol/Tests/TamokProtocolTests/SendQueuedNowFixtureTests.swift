import Foundation
@testable import TamokProtocol
import Testing

/// Send now on a queued message (TAM-184): one write without text, with or without the shell instance.
@Suite(.timeLimit(.minutes(5)))
struct SendQueuedNowFixtureTests {
  @Test func framesMatchGoldenFile() throws {
    let entry = TranscriptEntry(id: "q", role: .user, text: "queued", kind: .queued)
    let review = try #require(QueueReview(turn: KeeperKeyboardFixtureTests.instance, entries: [entry]))
    let frames: [ClientFrame] = [
      .sendQueuedNow(requestId: "r-1", sessionId: "claude-1"),
      .sendQueuedNow(
        requestId: "r-2", sessionId: "keeper:build", terminalInstance: KeeperKeyboardFixtureTests.instance
      ),
      .deliverReviewedQueue(requestId: "r-3", sessionId: "s", terminalInstance: nil, review: review),
    ]
    try GoldenFixture.assert(frames, file: "client-send-queued-now.v1.json")
  }

  @Test func reviewedFrameBindsEntryIdentityContentOrderAndTurn() throws {
    let a = TranscriptEntry(id: "a", role: .user, text: "hello", kind: .queued)
    let b = TranscriptEntry(id: "b", role: .user, text: "hello", kind: .queued)
    let turn = UUID()
    let review = try #require(QueueReview(turn: turn, entries: [a, b]))
    #expect(review != QueueReview(turn: turn, entries: [b, a]))
    #expect(review != QueueReview(turn: UUID(), entries: [a, b]))
    let frame = ClientFrame.deliverReviewedQueue(requestId: "r", sessionId: "s", terminalInstance: nil, review: review)
    let data = try WireCoding.wireEncoder().encode(frame)
    #expect(try WireCoding.decoder().decode(ClientFrame.self, from: data) == frame)
    #expect(ClientFrame.requestId(inUndecodable: data) == "r")
  }

  @Test func aFrameWithoutAnInstanceDecodesWithNil() throws {
    let json = #"{"sendQueuedNow":{"requestId":"r","sessionId":"s"}}"#
    let frame = try WireCoding.decoder().decode(ClientFrame.self, from: Data(json.utf8))
    #expect(frame == .sendQueuedNow(requestId: "r", sessionId: "s", terminalInstance: nil))
  }

  @Test func theCapabilityHasItsOwnBit() {
    let others: [SessionCapabilities] = [
      .readScreen, .readTranscript, .sendText, .sendKeys, .answerPermission, .resize, .readTerminalHistory, .liveDraft,
      .park, .storeAttachmentInRepository,
    ]
    #expect(others.allSatisfy { $0.isDisjoint(with: .sendQueuedNow) })
    #expect(SessionCapabilities.sendQueuedNow.rawValue == 1 << 19)
  }

  @Test func anOlderHostCanAnswerTheFrameItCannotDecode() {
    let json = #"{"sendQueuedNow":{"requestId":"r-9","sessionId":"s"}}"#
    #expect(ClientFrame.requestId(inUndecodable: Data(json.utf8)) == "r-9")
  }
}
