import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// Antigravity's `<USER_REQUEST>` wrapper from older hosts, outbox items stuck in an idle session, and the chat's
/// bottom anchor.
@Suite(.timeLimit(.minutes(5)))
struct ChatOutboxHotfixTests {
  /// Stands in for 00:26 in the reported session; only differences from it matter.
  private static let base = Date(timeIntervalSince1970: 1_800_000_000)
  private static let wrapped = """
  <USER_REQUEST>
  Ship the parser fix
  </USER_REQUEST>
  <ADDITIONAL_METADATA>
  The current local time is: 2026-12-10T08:06:32+02:00.
  </ADDITIONAL_METADATA>
  <USER_SETTINGS_CHANGE>
  The user changed setting `Model Selection`.
  </USER_SETTINGS_CHANGE>
  """

  private func storage(_ root: URL) -> ComposerDraftStore {
    ComposerDraftStore(root: root, key: HostSessionKey(hostId: "mac-one", sessionId: "s1"))
  }

  private func item(_ text: String, _ state: OutgoingMessage.State, sentAt: Date) -> OutgoingMessage {
    let item = OutgoingMessage(draft: text, files: [], interrupt: false, existingIDs: [], createdAt: sentAt)
    item.state = state
    item.submittedText = text
    item.sentAt = sentAt
    return item
  }

  // MARK: - Wrapper

  @Test func wrappedEchoFromAnOlderHostMatchesTheSentMessage() {
    let sent = item("Ship the parser fix", .delivered, sentAt: Self.base)
    let echo = TranscriptEntry(
      id: "step-4",
      role: .user,
      text: Self.wrapped,
      timestamp: Self.base.addingTimeInterval(1)
    )
    #expect(sent.matches(echo))
    #expect(OutgoingMessage.unwrapUserRequest(Self.wrapped) == "Ship the parser fix")
  }

  @Test func unwrapLeavesOrdinaryAndUserWrittenTextAlone() {
    #expect(OutgoingMessage.unwrapUserRequest("Plain text") == "Plain text")
    #expect(OutgoingMessage.unwrapUserRequest("Render <note>hi</note>") == "Render <note>hi</note>")
    let mentions = "<USER_REQUEST>\nWhy `<USER_REQUEST>` and `</USER_REQUEST>`?\n</USER_REQUEST>"
    #expect(OutgoingMessage.unwrapUserRequest(mentions) == "Why `<USER_REQUEST>` and `</USER_REQUEST>`?")
    let unclosed = "<USER_REQUEST>\nCut off\n<ADDITIONAL_METADATA>\nt\n</ADDITIONAL_METADATA>"
    #expect(OutgoingMessage.unwrapUserRequest(unclosed) == "Cut off")
    // A different message still does not match.
    let sent = item("Something else", .delivered, sentAt: Self.base)
    #expect(!sent.matches(TranscriptEntry(id: "x", role: .user, text: Self.wrapped, timestamp: Self.base)))
  }

  @Test func wrappedEchoRetiresTheOutboxItemSoTheMessageShowsOnce() async {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let (model, _) = SessionDetailModelTests().make(permission: nil, draftStore: storage(root))
    model.deliveryNow = { Self.base }
    model.draft = "Ship the parser fix"
    await model.send()
    #expect(model.outbox.first?.state == .delivered)
    let echo = TranscriptEntry(
      id: "step-4",
      role: .user,
      text: Self.wrapped,
      timestamp: Self.base.addingTimeInterval(1)
    )
    model.store.apply(.transcript(sessionId: "s1", entries: [echo], replace: false))
    model.reconcile()
    #expect(model.outbox.isEmpty)
    #expect(model.transcript.filter { $0.role == .user }.map(\.id) == ["step-4"])
  }

  // MARK: - Stale outbox items in an idle session

  /// Sent at 00:25-00:26, the agent's last turn at 00:26, reopened at 08:10: nothing may stay stuck.
  @Test func eightHourIdleSessionPrunesDeliveredAndUnconfirmedItems() {
    let sentAt = Self.base
    let host = [
      TranscriptEntry(id: "u", role: .user, text: "Earlier", timestamp: sentAt.addingTimeInterval(-60)),
      TranscriptEntry(id: "a", role: .assistant, text: "Done", timestamp: sentAt.addingTimeInterval(30)),
    ]
    let now = sentAt.addingTimeInterval(7 * 3600 + 44 * 60)
    #expect(item("Delivered", .delivered, sentAt: sentAt).isStale(hostEntries: host, now: now))
    #expect(item("Unconfirmed", .unconfirmed, sentAt: sentAt).isStale(hostEntries: host, now: now))
    // While the host transcript is not yet loaded, nothing is pruned prematurely.
    #expect(!item("Delivered", .delivered, sentAt: sentAt).isStale(hostEntries: [], now: now))
    #expect(!item("Unconfirmed", .unconfirmed, sentAt: sentAt).isStale(hostEntries: [], now: now))
    // A failed send keeps its Retry until newer host turns prove it is past the match window.
    #expect(!item("Failed", .failed, sentAt: sentAt).isStale(hostEntries: host, now: now))
  }

  @Test func recentItemsStayAndThresholdsApply() {
    let sentAt = Self.base
    let reply = [TranscriptEntry(id: "a", role: .assistant, text: "Ok", timestamp: sentAt.addingTimeInterval(30))]
    let olderOnly = [TranscriptEntry(id: "a", role: .assistant, text: "Ok", timestamp: sentAt.addingTimeInterval(-30))]
    let delivered = item("D", .delivered, sentAt: sentAt)
    #expect(!delivered.isStale(hostEntries: olderOnly, now: sentAt.addingTimeInterval(899)))
    #expect(delivered.isStale(hostEntries: olderOnly, now: sentAt.addingTimeInterval(900)))
    let unconfirmed = item("U", .unconfirmed, sentAt: sentAt)
    // An agent reply after the send: 15 minutes.
    #expect(!unconfirmed.isStale(hostEntries: reply, now: sentAt.addingTimeInterval(899)))
    #expect(unconfirmed.isStale(hostEntries: reply, now: sentAt.addingTimeInterval(900)))
    // No reply since the send: kept for 2 hours, then pruned.
    #expect(!unconfirmed.isStale(hostEntries: olderOnly, now: sentAt.addingTimeInterval(7199)))
    #expect(unconfirmed.isStale(hostEntries: olderOnly, now: sentAt.addingTimeInterval(7200)))
    // A sending item is never stale.
    #expect(!item("S", .sending, sentAt: sentAt).isStale(hostEntries: reply, now: sentAt.addingTimeInterval(86400)))
  }

  @Test func reopeningAnIdleSessionClearsTheStuckRows() {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let (model, _) = SessionDetailModelTests().make(permission: nil, draftStore: storage(root))
    let delivered = item("Never echoed", .delivered, sentAt: Self.base.addingTimeInterval(-60))
    let unconfirmed = item("Unknown", .unconfirmed, sentAt: Self.base)
    model.outbox = [delivered, unconfirmed]
    model.store.apply(.transcript(sessionId: "s1", entries: [
      TranscriptEntry(id: "last", role: .assistant, text: "Idle now", timestamp: Self.base),
    ], replace: true))
    model.deliveryNow = { Self.base.addingTimeInterval(5 * 60) }
    model.reconcile()
    #expect(model.outbox.map(\.id) == [delivered.id, unconfirmed.id])
    model.deliveryNow = { Self.base.addingTimeInterval(7 * 3600 + 44 * 60) }
    model.reconcile()
    #expect(model.outbox.isEmpty)
    #expect(model.transcript.map(\.id) == ["last"])
  }

  @Test func deliveredDismissAppearsOnceTheEchoIsOverdue() {
    let delivered = item("D", .delivered, sentAt: Self.base)
    #expect(!delivered.offersDeliveredDismiss(now: Self.base.addingTimeInterval(119)))
    #expect(delivered.offersDeliveredDismiss(now: Self.base.addingTimeInterval(120)))
    #expect(!item("S", .sending, sentAt: Self.base).offersDeliveredDismiss(now: Self.base.addingTimeInterval(600)))
  }

  // MARK: - Bottom anchor

  @Test func bottomAnchorSnapsOnlyWhenFollowingAndTheBottomLeftTheView() {
    // Following, the content grew: snap.
    #expect(ChatBottomAnchor.needsSnap(
      following: true, userScrolling: false, oldScrollableHeight: 100, newScrollableHeight: 180, distanceFromBottom: 80
    ))
    // Already exactly at the bottom after the change: nothing to do.
    #expect(!ChatBottomAnchor.needsSnap(
      following: true, userScrolling: false, oldScrollableHeight: 100, newScrollableHeight: 180, distanceFromBottom: 0
    ))
    // Past the end of the content while idle (the blank viewport): re-anchor even without a height change.
    #expect(ChatBottomAnchor.needsSnap(
      following: true, userScrolling: false, oldScrollableHeight: 180, newScrollableHeight: 180,
      distanceFromBottom: -400
    ))
    // Rubber-banding under the user's finger is left alone.
    #expect(!ChatBottomAnchor.needsSnap(
      following: true, userScrolling: true, oldScrollableHeight: 180, newScrollableHeight: 180, distanceFromBottom: -40
    ))
    // A reader who scrolled up keeps the position.
    #expect(!ChatBottomAnchor.needsSnap(
      following: false, userScrolling: false, oldScrollableHeight: 100, newScrollableHeight: 180,
      distanceFromBottom: -400
    ))
  }

  @Test func sentinelLeavesRoomForTheToBottomButton() {
    let following = ChatBottomAnchor.bottomInset(showsToBottomButton: false)
    let scrolledUp = ChatBottomAnchor.bottomInset(showsToBottomButton: true)
    #expect(following == ChatBottomAnchor.bottomPadding)
    // The button is 44 pt with a 16 pt margin; the last caption must end above it.
    #expect(scrolledUp >= 44 + 16)
  }

  @Test func largeToolGroupsPaginateAndCapInlinePreviews() {
    #expect(ToolGroupView.initialVisibleLimit == 20)
    #expect(ToolGroupView.nextVisibleLimit(current: 20, total: 106) == 50)
    #expect(ToolGroupView.nextVisibleLimit(current: 80, total: 106) == 106)

    let short = ToolGroupView.inlinePreview("git status")
    #expect(!short.truncated && short.text == "git status")

    let huge = String(repeating: "x", count: 2000)
    let preview = ToolGroupView.inlinePreview(huge)
    #expect(preview.truncated)
    #expect(preview.text.count == ToolGroupView.maxInlineCharacters + 1)
    #expect(preview.text.hasSuffix("…"))
  }
}
