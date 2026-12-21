import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// Another attempt at a message that was not sent.
@Suite(.timeLimit(.minutes(5)))
struct RetryTests {
  @Test func anotherAttemptComesAfterTheMessagesSentSince() async throws {
    let (model, client) = SessionDetailModelTests().make(permission: nil)
    client.nextError = .server(WireError(code: .refused, message: "Busy", noSessionInput: true))
    model.draft = "First"
    await model.send()
    let first = try #require(model.outbox.first)
    model.draft = "Second"
    await model.send()
    let second = TranscriptEntry(id: "b", role: .user, text: "Second", timestamp: .now)
    let reply = TranscriptEntry(id: "r", role: .assistant, text: "Done", timestamp: .now)
    model.store.apply(.transcript(sessionId: "s1", entries: [second, reply], replace: true))
    model.reconcile()
    #expect(model.transcript.map(\.text) == ["First", "Second", "Done"])
    await model.retry(first.id)
    #expect(model.transcript.map(\.text) == ["Second", "Done", "First"])
    let echo = TranscriptEntry(id: "a", role: .user, text: "First", timestamp: .now)
    model.store.apply(.transcript(sessionId: "s1", entries: [second, reply, echo], replace: true))
    model.reconcile()
    #expect(model.outbox.isEmpty && model.transcript.map(\.text) == ["Second", "Done", "First"])
  }

  @Test func aStopThatFailedCanBeRetriedOnceTheAgentIsIdle() async throws {
    let (model, client) = SessionDetailModelTests().make(permission: nil, state: .working)
    model.draft = "Use pnpm"
    client.nextError = .notConnected
    await model.stop()
    let item = try #require(model.outbox.first)
    #expect(item.canRetry)
    var row = try #require(model.session)
    row.state = .idle
    model.store.apply(.sessionUpdated(seq: 2, session: row))
    await model.retry(item.id)
    #expect(item.state == .delivered && client.calls == [.interrupt("Use pnpm", "s1"), .interrupt("Use pnpm", "s1")])
  }

  /// The first attempt may have arrived, so a second one that never went out is not "Not sent".
  @Test(arguments: [true, false])
  func aFailedSendAgainStaysUnknown(refused: Bool) async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let disk = ComposerDraftStore(root: root, key: HostSessionKey(hostId: "mac", sessionId: "s1"))
    let (model, client) = SessionDetailModelTests().make(permission: nil, draftStore: disk)
    model.receiptLookups.sleep = { _ in }
    client.beforeTextReceipt = { _ in client.nextError = .timeout }
    model.draft = "Ship it"
    await model.send()
    await model.receiptLookups.task?.value
    let item = try #require(model.outbox.first)
    let original = item.requestId
    #expect(item.isUnknown)

    client.beforeTextReceipt = nil
    client.nextError = refused
      ? .server(WireError(code: .refused, message: "Busy", noSessionInput: true)) : .notConnected
    await model.sendAgain(item.id)
    #expect(item.isUnknown && !item.canRetry && item.requestId == original)
    #expect(item.receiptRefusal == OutgoingMessage.notSentAgainMessage)
    let (reopened, _) = SessionDetailModelTests().make(permission: nil, draftStore: disk)
    let saved = try #require(reopened.outbox.first)
    #expect(saved.state == .unconfirmed && !saved.canRetry && saved.requestId == original, "it is checked again")

    // The first attempt's echo still settles it.
    let echo = TranscriptEntry(id: "a", role: .user, text: "Ship it", timestamp: item.sentAt)
    model.store.apply(.transcript(sessionId: "s1", entries: [echo], replace: true))
    model.reconcile()
    #expect(model.outbox.isEmpty)
  }

  /// The phone was away for hours. The outcome must be readable before the message may go.
  @Test func anOldMessageStaysWhenItsOutcomeTurnsOutToBeUnknown() async {
    let (model, client) = SessionDetailModelTests().make(permission: nil)
    let sent = Date(timeIntervalSince1970: 1_800_000_000)
    model.deliveryNow = { sent }
    model.receiptLookups.sleep = { _ in }
    client.beforeTextReceipt = { _ in
      model.store.setConnection(.reconnecting(since: .now, attempt: 1))
      client.nextError = .closed
    }
    model.draft = "Ship it"
    await model.send()
    let reply = TranscriptEntry(id: "r", role: .assistant, text: "Later", timestamp: sent.addingTimeInterval(10000))
    model.store.apply(.transcript(sessionId: "s1", entries: [reply], replace: true))
    model.deliveryNow = { sent.addingTimeInterval(3 * 3600) }
    model.store.setConnection(.live, liveID: UUID())
    model.resumeReceiptLookups()
    await model.receiptLookups.task?.value
    #expect(model.outbox.first?.isUnknown == true)
    model.deliveryNow = { sent.addingTimeInterval(4 * 3600) }
    model.reconcile()
    #expect(model.outbox.isEmpty)
  }
}
