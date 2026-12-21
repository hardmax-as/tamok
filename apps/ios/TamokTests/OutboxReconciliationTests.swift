import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// Regression tests for outbox reconciliation head-of-line unblocking, stale pruning, and explicit dismiss.
@Suite(.timeLimit(.minutes(5)))
struct OutboxReconciliationTests {
  private static let base = Date(timeIntervalSince1970: 1_800_000_000)

  private func storage(_ root: URL, session: String = "s1") -> ComposerDraftStore {
    ComposerDraftStore(root: root, key: HostSessionKey(hostId: "mac-one", sessionId: session))
  }

  @Test func earlierUnconfirmedAndFailedItemsDoNotBlockLaterMatchedSendsFromRetiring() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let (model, client) = SessionDetailModelTests().make(permission: nil, draftStore: storage(root))

    // 1. First send times out -> `.unconfirmed` with `canCheckReceipt == true`.
    model.deliveryNow = { Self.base.addingTimeInterval(10) }
    model.draft = "First uncertain"
    client.beforeTextReceipt = { _ in client.nextError = .timeout }
    await model.send()
    let unconfirmed = try #require(model.outbox.first)
    #expect(unconfirmed.state == .unconfirmed && unconfirmed.canCheckReceipt)

    // 2. Second send fails cleanly -> `.failed`.
    model.deliveryNow = { Self.base.addingTimeInterval(15) }
    model.draft = "Second failed"
    client.beforeTextReceipt = { _ in client.nextError = .notConnected }
    await model.send()
    let failed = try #require(model.outbox.last)
    #expect(failed.state == .failed)

    // 3. Third send succeeds and echoes immediately from the host.
    client.beforeTextReceipt = nil
    model.deliveryNow = { Self.base.addingTimeInterval(20) }
    model.draft = "Third delivered"
    await model.send()
    let echo3 = TranscriptEntry(
      id: "echo-3", role: .user, text: "Third delivered", timestamp: Self.base.addingTimeInterval(21)
    )
    model.store.apply(.transcript(sessionId: "s1", entries: [echo3], replace: false))
    model.reconcile()

    // The third matched send retired cleanly without waiting on the earlier `.unconfirmed` or `.failed` items.
    #expect(model.outbox.map(\.id) == [unconfirmed.id, failed.id])
    #expect(model.deliveredOrder == ["echo-3"])
    #expect(unconfirmed.followedByHostID == "echo-3")
    #expect(model.transcript.map(\.id) == [unconfirmed.id, failed.id, "echo-3"])

    // If the earlier `.unconfirmed` send later echoes, it retires and preserves send order ahead of `echo-3`.
    let echo1 = TranscriptEntry(
      id: "echo-1", role: .user, text: "First uncertain", timestamp: Self.base.addingTimeInterval(11)
    )
    model.store.apply(.transcript(sessionId: "s1", entries: [echo1], replace: false))
    model.reconcile()
    #expect(model.outbox.map(\.id) == [failed.id])
    #expect(model.deliveredOrder == ["echo-1", "echo-3"])
  }

  @Test func activelySendingItemHoldsBackLaterMatchedSendUntilItFinishes() {
    let (model, _) = SessionDetailModelTests().make(permission: nil)
    model.deliveryNow = { Self.base.addingTimeInterval(20) }

    let sending = OutgoingMessage(draft: "Still uploading", files: [], interrupt: false, existingIDs: [])
    sending.state = .sending
    sending.sentAt = Self.base.addingTimeInterval(10)

    let matchedLater = OutgoingMessage(draft: "Already echoed", files: [], interrupt: false, existingIDs: [])
    matchedLater.state = .delivered
    matchedLater.submittedText = "Already echoed"
    matchedLater.sentAt = Self.base.addingTimeInterval(15)

    model.outbox = [sending, matchedLater]
    model.persistedSends = [sending, matchedLater]
    let echo = TranscriptEntry(
      id: "echo-later", role: .user, text: "Already echoed", timestamp: Self.base.addingTimeInterval(16)
    )
    model.store.apply(.transcript(sessionId: "s1", entries: [echo], replace: false))
    model.reconcile()
    #expect(model.outbox.map(\.id) == [sending.id, matchedLater.id])

    // Once the in-flight send settles to `.unconfirmed`, the later matched send retires immediately.
    sending.state = .unconfirmed
    sending.canCheckReceipt = true
    model.reconcile()
    #expect(model.outbox.map(\.id) == [sending.id])
    #expect(model.deliveredOrder == ["echo-later"])
  }

  @Test func staleUnconfirmedAndDeliveredItemsArePrunedAndPersistedWhenHostMovesPastMatchWindow() {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let disk = storage(root)
    let (model, _) = SessionDetailModelTests().make(permission: nil, draftStore: disk)

    let oldUnconfirmed = OutgoingMessage(
      draft: "Old unconfirmed", files: [], interrupt: false, existingIDs: [], createdAt: Self.base
    )
    oldUnconfirmed.state = .unconfirmed
    oldUnconfirmed.canCheckReceipt = true
    oldUnconfirmed.unknownReceipts = OutgoingMessage.maxUnknownReceipts
    oldUnconfirmed.submittedText = "Old unconfirmed"
    oldUnconfirmed.sentAt = Self.base

    let oldDelivered = OutgoingMessage(
      draft: "Old delivered", files: [], interrupt: false, existingIDs: [], createdAt: Self.base.addingTimeInterval(30)
    )
    oldDelivered.state = .delivered
    oldDelivered.submittedText = "Old delivered"
    oldDelivered.sentAt = Self.base.addingTimeInterval(30)

    let activeSending = OutgoingMessage(
      draft: "Sending right now", files: [], interrupt: false, existingIDs: [], createdAt: Self.base
    )
    activeSending.state = .sending
    activeSending.sentAt = Self.base

    model.outbox = [oldUnconfirmed, oldDelivered, activeSending]
    model.persistedSends = model.outbox
    model.saveComposerDraft()

    // Empty host transcript must never prune anything.
    model.deliveryNow = { Self.base.addingTimeInterval(3600) }
    model.reconcile()
    #expect(model.outbox.count == 3)

    // Confirmed newer host entries well past the 600 s match window prune stale items but keep `.sending`.
    let freshTurn = TranscriptEntry(
      id: "fresh-1", role: .user, text: "Fresh message two days later",
      timestamp: Self.base.addingTimeInterval(48 * 3600)
    )
    model.deliveryNow = { Self.base.addingTimeInterval(48 * 3600 + 5) }
    model.store.apply(.transcript(sessionId: "s1", entries: [freshTurn], replace: true))
    model.reconcile()
    #expect(model.outbox.map(\.id) == [activeSending.id])

    // Once the active send finishes (or without it), stale items are gone even after reopening from disk.
    model.outbox.removeAll()
    model.persistedSends.removeAll()
    model.saveComposerDraft()
    let (reopened, _) = SessionDetailModelTests().make(permission: nil, draftStore: storage(root))
    #expect(reopened.outbox.isEmpty)
    #expect(reopened.persistedSends.isEmpty)
  }

  @Test func stalePruningPersistsToDiskWithoutRemovingRecentUnconfirmedOrFailedItems() {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let disk = storage(root)
    let (model, _) = SessionDetailModelTests().make(permission: nil, draftStore: disk)

    let staleItem = OutgoingMessage(
      draft: "From yesterday", files: [], interrupt: false, existingIDs: [], createdAt: Self.base
    )
    staleItem.state = .unconfirmed
    staleItem.canCheckReceipt = true
    staleItem.unknownReceipts = OutgoingMessage.maxUnknownReceipts
    staleItem.submittedText = "From yesterday"
    staleItem.sentAt = Self.base

    let recentTime = Self.base.addingTimeInterval(24 * 3600)
    let recentUnconfirmed = OutgoingMessage(
      draft: "Recent unconfirmed", files: [], interrupt: false, existingIDs: [], createdAt: recentTime
    )
    recentUnconfirmed.state = .unconfirmed
    recentUnconfirmed.canCheckReceipt = true
    recentUnconfirmed.submittedText = "Recent unconfirmed"
    recentUnconfirmed.sentAt = recentTime

    let recentFailed = OutgoingMessage(
      draft: "Recent failed", files: [], interrupt: false, existingIDs: [], createdAt: recentTime.addingTimeInterval(60)
    )
    recentFailed.state = .failed
    recentFailed.sentAt = recentTime.addingTimeInterval(60)

    model.outbox = [staleItem, recentUnconfirmed, recentFailed]
    model.persistedSends = model.outbox
    model.saveComposerDraft()

    // 10 minutes after recent items (<15 min): stale yesterday item is pruned, recent items stay intact.
    let tenMinLater = recentTime.addingTimeInterval(600)
    model.deliveryNow = { tenMinLater }
    model.store.apply(.transcript(sessionId: "s1", entries: [
      TranscriptEntry(id: "new-turn", role: .assistant, text: "Reply", timestamp: tenMinLater),
    ], replace: true))
    model.reconcile()

    #expect(model.outbox.map(\.id) == [recentUnconfirmed.id, recentFailed.id])
    let (reopened, _) = SessionDetailModelTests().make(permission: nil, draftStore: storage(root))
    #expect(reopened.outbox.map(\.id) == [recentUnconfirmed.id, recentFailed.id])
  }

  @Test func truncatedCompactedTranscriptPrunesUnmatchableDeliveredAndAgedUnconfirmedItems() {
    let delivered = OutgoingMessage(draft: "Compacted away", files: [], interrupt: false, existingIDs: [])
    delivered.state = .delivered
    delivered.submittedText = "Compacted away"
    delivered.sentAt = Self.base

    let unconfirmed = OutgoingMessage(draft: "Aged unconfirmed", files: [], interrupt: false, existingIDs: [])
    unconfirmed.state = .unconfirmed
    unconfirmed.submittedText = "Aged unconfirmed"
    unconfirmed.sentAt = Self.base

    // Truncated transcript whose oldest entry is 650 s past `sentAt` (beyond 600 s match window).
    let truncated = [
      TranscriptEntry(
        id: "t1",
        role: .assistant,
        text: "After compaction",
        timestamp: Self.base.addingTimeInterval(650)
      ),
    ]
    // At 11 min elapsed (<15 min), `.delivered` is pruned immediately while recent `.unconfirmed` is kept.
    #expect(delivered.isStale(hostEntries: truncated, now: Self.base.addingTimeInterval(660)))
    #expect(!unconfirmed.isStale(hostEntries: truncated, now: Self.base.addingTimeInterval(660)))
    // At 15+ min elapsed, `.unconfirmed` is also stale and pruned.
    #expect(unconfirmed.isStale(hostEntries: truncated, now: Self.base.addingTimeInterval(900)))
  }

  @Test func dismissOutgoingRemovesUnconfirmedAndFailedItemsPersistsAndIgnoresSending() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let disk = storage(root)
    let (model, client) = SessionDetailModelTests().make(permission: nil, draftStore: disk)

    model.draft = "Stuck photo"
    model.attach(name: "shot.png", data: Data([1, 2, 3]))
    client.beforeTextReceipt = { _ in client.nextError = .timeout }
    await model.send()
    let unconfirmed = try #require(model.outbox.first)
    #expect(unconfirmed.state == .unconfirmed)

    model.draft = "Failed text"
    client.beforeTextReceipt = { _ in client.nextError = .notConnected }
    await model.send()
    let failed = try #require(model.outbox.last)
    #expect(failed.state == .failed)

    let attachmentID = try #require(unconfirmed.files.first?.id)
    #expect(FileManager.default.fileExists(atPath: disk.directory.appending(path: attachmentID.uuidString).path))

    let active = OutgoingMessage(draft: "In flight", files: [], interrupt: false, existingIDs: [])
    active.state = .sending
    model.outbox.append(active)

    // Dismissing an actively sending item is ignored.
    model.dismissOutgoing(active.id)
    #expect(model.outbox.contains { $0.id == active.id })

    // Dismissing `.unconfirmed` and `.failed` removes them from outbox, persistedSends, and disk.
    model.dismissOutgoing(unconfirmed.id)
    model.dismissOutgoing(failed.id)
    #expect(model.outbox.map(\.id) == [active.id])
    #expect(model.persistedSends.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: disk.directory.appending(path: attachmentID.uuidString).path))

    let (reopened, _) = SessionDetailModelTests().make(permission: nil, draftStore: storage(root))
    #expect(reopened.outbox.isEmpty)
    #expect(reopened.persistedSends.isEmpty)
  }
}
