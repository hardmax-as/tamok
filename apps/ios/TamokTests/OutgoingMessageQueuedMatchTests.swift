import Foundation
@testable import Tamok
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct OutgoingMessageQueuedMatchTests {
  @Test func matchesTruncatedAgyQueuedPreviewWithAsciiOrUnicodeEllipsis() {
    let now = Date()
    let submitted = "Please inspect the failing host continuity tests and verify every adapter before reporting back"
    let item = OutgoingMessage(draft: submitted, files: [], interrupt: false, existingIDs: [], createdAt: now)
    item.sentAt = now
    item.submittedText = submitted

    let asciiTruncated = TranscriptEntry(
      id: "gemini-queue:1", role: .user,
      text: "Please inspect the failing host continuity tests and verify eve...",
      timestamp: now.addingTimeInterval(1), kind: .queued
    )
    let unicodeTruncated = TranscriptEntry(
      id: "gemini-queue:2", role: .user,
      text: "Please inspect the failing host continuity tests and verify eve…",
      timestamp: now.addingTimeInterval(1), kind: .queued
    )
    #expect(item.matches(asciiTruncated))
    #expect(item.matches(unicodeTruncated))
  }

  @Test func refusesShortOrNonMatchingTruncatedPreviewsAndNonQueuedRows() {
    let now = Date()
    let submitted = "Please inspect the failing host continuity tests and verify every adapter"
    let item = OutgoingMessage(draft: submitted, files: [], interrupt: false, existingIDs: [], createdAt: now)
    item.sentAt = now
    item.submittedText = submitted

    let tooShort = TranscriptEntry(
      id: "gemini-queue:short", role: .user, text: "Please...", timestamp: now.addingTimeInterval(1), kind: .queued
    )
    let differentPrefix = TranscriptEntry(
      id: "gemini-queue:other", role: .user, text: "Different long message prefix...",
      timestamp: now.addingTimeInterval(1), kind: .queued
    )
    let ordinaryTruncated = TranscriptEntry(
      id: "user:ordinary", role: .user,
      text: "Please inspect the failing host continuity tests and verify eve...",
      timestamp: now.addingTimeInterval(1), kind: nil
    )
    #expect(!item.matches(tooShort))
    #expect(!item.matches(differentPrefix))
    #expect(!item.matches(ordinaryTruncated))
  }

  @Test func matchesQueuedMessageEchoedMoreThanTenMinutesAfterSend() {
    let sentAt = Date(timeIntervalSince1970: 1_800_000_000)
    let submitted = "Can we add session rename and remote worktree cleanup from mobile?"
    let item = OutgoingMessage(
      draft: submitted, files: [], interrupt: false, existingIDs: ["step-1"], createdAt: sentAt
    )
    item.sentAt = sentAt
    item.submittedText = submitted
    item.state = .delivered

    // Queued for 12 minutes while the agent finished an earlier build turn.
    let delayedEcho = TranscriptEntry(
      id: "step-2",
      role: .user,
      text: submitted,
      timestamp: sentAt.addingTimeInterval(720)
    )
    #expect(item.matches(delayedEcho))

    // An older ID that existed before Send must still never match.
    let preexisting = TranscriptEntry(
      id: "step-1",
      role: .user,
      text: submitted,
      timestamp: sentAt.addingTimeInterval(720)
    )
    #expect(!item.matches(preexisting))
  }
}
