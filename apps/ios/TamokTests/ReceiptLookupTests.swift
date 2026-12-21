import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// A message whose answer was lost finds out by itself whether it arrived, and is never sent again without a tap.
@Suite(.timeLimit(.minutes(5)))
struct ReceiptLookupTests {
  final class Pauses {
    var taken: [Duration] = []
  }

  struct Harness {
    let model: SessionDetailModel
    let client: FakeHostClient
    let pauses = Pauses()

    var texts: Int {
      client.calls.count {
        if case .text = $0 {
          true
        } else {
          false
        }
      }
    }

    var lookups: Int {
      client.calls.count {
        if case .receipt = $0 {
          true
        } else {
          false
        }
      }
    }

    func goOffline() {
      model.store.setConnection(.reconnecting(since: .now, attempt: 1))
    }

    /// The host is live again; the session screen reacts to the new connection like this.
    func reconnect() {
      model.store.setConnection(.live, liveID: UUID())
      model.resumeReceiptLookups()
    }

    func settle() async {
      await model.receiptLookups.task?.value
    }

    /// The text goes out, and the connection drops before the answer.
    func loseAnswer(to text: String) async throws -> OutgoingMessage {
      client.beforeTextReceipt = { [model, client] _ in
        model.store.setConnection(.reconnecting(since: .now, attempt: 1))
        client.nextError = .closed
      }
      model.draft = text
      await model.send()
      client.beforeTextReceipt = nil
      let item = try #require(model.outbox.last)
      #expect(item.state == .unconfirmed && item.awaitsReceipt)
      return item
    }
  }

  private func make(draftStore: ComposerDraftStore? = nil) -> Harness {
    let (model, client) = SessionDetailModelTests().make(permission: nil, draftStore: draftStore)
    let harness = Harness(model: model, client: client)
    model.receiptLookups.sleep = { [pauses = harness.pauses] in pauses.taken.append($0) }
    return harness
  }

  private static let refusal = ConnectionError.server(
    WireError(code: .refused, message: "The terminal was busy.", noSessionInput: true)
  )

  // MARK: - Outcomes

  @Test func aLostAnswerBecomesDeliveredAfterReconnectWithoutATap() async throws {
    let harness = make()
    let item = try await harness.loseAnswer(to: "Ship it")
    await harness.settle()
    #expect(harness.lookups == 0, "nothing can be asked while offline")
    harness.client.receiptKnown = true
    harness.reconnect()
    await harness.settle()
    #expect(item.state == .delivered)
    #expect(harness.client.calls == [.text("Ship it", "s1"), .receipt(item.requestId)])
  }

  @Test func aMessageTheHostNeverTypedBecomesNotSentAndOnlyRetrySendsIt() async throws {
    let harness = make()
    let item = try await harness.loseAnswer(to: "Ship it")
    harness.client.nextError = Self.refusal
    harness.reconnect()
    await harness.settle()
    #expect(item.state == .failed && item.canRetry && item.receiptRefusal == "The terminal was busy.")
    #expect(harness.model.draft.isEmpty && item.draft == "Ship it")
    harness.reconnect()
    await harness.settle()
    #expect(harness.texts == 1 && harness.lookups == 1, "a settled message is not asked about or sent again")
    await harness.model.retry(item.id)
    #expect(item.state == .delivered && harness.texts == 2 && harness.model.draft.isEmpty)
  }

  @Test func aNotSentOutcomeLeavesANewDraftAlone() async throws {
    let harness = make()
    let item = try await harness.loseAnswer(to: "First")
    harness.model.draft = "Second"
    harness.client.nextError = Self.refusal
    harness.reconnect()
    await harness.settle()
    #expect(item.state == .failed && item.draft == "First" && harness.model.draft == "Second")
  }

  @Test func aHostThatCannotSayEndsAsUnknownAfterThreeAnswers() async throws {
    let harness = make()
    let item = try await harness.loseAnswer(to: "Ship it")
    harness.reconnect()
    await harness.settle()
    #expect(item.state == .unconfirmed && item.isUnknown && !item.canRetry)
    #expect(harness.lookups == 3 && harness.texts == 1)
    #expect(harness.pauses.taken == [.seconds(2), .seconds(4)])
    harness.reconnect()
    await harness.settle()
    await harness.model.retry(item.id)
    #expect(harness.lookups == 3 && harness.texts == 1)
  }

  @Test func aTimeoutOnALiveSocketIsLookedUpAtOnceAndASilentSocketIsReplaced() async throws {
    let harness = make()
    harness.client.beforeTextReceipt = { [client = harness.client] _ in client.nextError = .timeout }
    harness.client.beforeReceipt = { [client = harness.client] in
      client.nextError = client.calls.contains(.reconnect) ? nil : .timeout
      client.receiptKnown = true
    }
    harness.model.draft = "Ship it"
    await harness.model.send()
    let item = try #require(harness.model.outbox.first)
    await harness.settle()
    #expect(item.state == .delivered)
    #expect(harness.client.calls == [
      .text("Ship it", "s1"), .receipt(item.requestId), .reconnect, .receipt(item.requestId),
    ])
  }

  @Test func aSilentSocketIsKeptWhileAnotherMessageUsesIt() async throws {
    let harness = make()
    let item = try await harness.loseAnswer(to: "Ship it")
    harness.model.store.setConnection(.live, liveID: UUID())
    harness.model.isSending = true
    harness.client.nextError = .timeout
    await harness.model.lookUpReceipt(item)
    #expect(item.awaitsReceipt && !harness.client.calls.contains(.reconnect))
  }

  // MARK: - When it looks

  @Test func aFlappingNetworkCannotStartLookupsFasterThanTheGrowingPause() async throws {
    let harness = make()
    let item = try await harness.loseAnswer(to: "Ship it")
    harness.client.beforeReceipt = { [client = harness.client] in
      harness.goOffline()
      client.nextError = .closed
    }
    for _ in 1 ... 7 {
      harness.reconnect()
      await harness.settle()
    }
    #expect(harness.pauses.taken == [1, 2, 4, 8, 15, 15, 15].map { .seconds($0) })
    #expect(harness.lookups == 7 && harness.texts == 1 && item.awaitsReceipt)

    // Reconnects during a pause start nothing.
    let (gate, open) = AsyncStream.makeStream(of: Void.self)
    let (pausing, paused) = AsyncStream.makeStream(of: Void.self)
    harness.model.receiptLookups.sleep = { _ in
      paused.finish()
      for await _ in gate {}
    }
    harness.reconnect()
    for await _ in pausing {}
    for _ in 1 ... 20 {
      harness.goOffline()
      harness.reconnect()
    }
    #expect(harness.lookups == 8)
    harness.client.beforeReceipt = nil
    harness.client.receiptKnown = true
    open.finish()
    await harness.settle()
    #expect(item.state == .delivered && harness.lookups == 9 && harness.texts == 1)
  }

  @Test func returningToTheForegroundLooksUpTheReceipt() async throws {
    let harness = make()
    let item = try await harness.loseAnswer(to: "Ship it")
    harness.client.receiptKnown = true
    harness.model.appIsActive = false
    harness.reconnect()
    await harness.settle()
    #expect(harness.lookups == 0)
    harness.model.appIsActive = true
    await harness.settle()
    #expect(item.state == .delivered && harness.texts == 1)
  }

  @Test func aRelaunchLooksUpAMessageTheAppDiedWith() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let key = HostSessionKey(hostId: "mac-one", sessionId: "s1")
    let first = make(draftStore: ComposerDraftStore(root: root, key: key))
    let sent = try await first.loseAnswer(to: "Ship it")
    let second = make(draftStore: ComposerDraftStore(root: root, key: key))
    second.client.receiptKnown = true
    second.reconnect()
    await second.settle()
    #expect(second.model.outbox.first?.state == .delivered)
    #expect(second.client.calls == [.receipt(sent.requestId)])
  }
}

// MARK: - Transcript echo

extension ReceiptLookupTests {
  /// The transcript the host sends again after a reconnect settles the message by itself, also when the host cannot
  /// answer a lookup.
  @Test(arguments: [TranscriptEntry.Kind?.none, .queued], [true, false])
  func theEchoAfterAReconnectSettlesAnUnconfirmedMessage(kind: TranscriptEntry.Kind?, looksUpFirst: Bool) async throws {
    let harness = make()
    let earlier = TranscriptEntry(id: "old", role: .user, text: "Ship it", timestamp: .now)
    harness.model.store.apply(.transcript(sessionId: "s1", entries: [earlier], replace: true))
    let item = try await harness.loseAnswer(to: "Ship it")
    harness.model.reconcile()
    #expect(harness.model.outbox.map(\.id) == [item.id], "an older message with the same text is not its echo")
    if looksUpFirst {
      harness.reconnect()
      await harness.settle()
      #expect(item.isUnknown)
    }
    let echo = TranscriptEntry(id: "new", role: .user, text: "Ship it", timestamp: .now, kind: kind)
    harness.model.store.apply(.transcript(sessionId: "s1", entries: [earlier, echo], replace: true))
    harness.model.reconcile()
    #expect(harness.model.outbox.isEmpty && harness.model.deliveredIDs == ["new"])
    #expect(harness.model.transcript.map(\.id) == ["old", "new"])
    #expect(harness.model.transcript.last?.kind == kind, "a queued message shows as queued, once")
    harness.reconnect()
    await harness.settle()
    #expect(harness.texts == 1)
  }

  @Test func anEchoThatWinsTheRaceAgainstTheLookupKeepsTheMessageSettled() async throws {
    let harness = make()
    _ = try await harness.loseAnswer(to: "Ship it")
    harness.client.beforeReceipt = { [model = harness.model, client = harness.client] in
      let echo = TranscriptEntry(id: "new", role: .user, text: "Ship it", timestamp: .now)
      model.store.apply(.transcript(sessionId: "s1", entries: [echo], replace: true))
      model.reconcile()
      client.nextError = Self.refusal
    }
    harness.reconnect()
    await harness.settle()
    #expect(harness.model.outbox.isEmpty && harness.model.draft.isEmpty)
  }

  @Test func aPastedEchoMatchesWithAndWithoutItsWrapper() {
    let item = OutgoingMessage(draft: "Run it", files: [], interrupt: false, existingIDs: [])
    item.submittedText = "Run it\nand explain `<pasted_content id=\"ab12\">`"
    let inner = "Run it\nand explain `<\\pasted_content id=\"ab12\">`"
    let wrapped = "<pasted_content id=\"cd34\">\n\(inner)\n</pasted_content id=\"cd34\">"
    for text in ["Run it\nand explain ``", wrapped] {
      #expect(item.matches(TranscriptEntry(id: "e", role: .user, text: text, timestamp: .now, kind: .queued)))
    }
    #expect(!item.matches(TranscriptEntry(id: "e", role: .user, text: "Run it", timestamp: .now)))
  }
}

// MARK: - Send again and Dismiss

extension ReceiptLookupTests {
  @Test func sendAgainNeedsATapAndKeepsAnUnansweredRequestID() async throws {
    let harness = make()
    let item = try await harness.loseAnswer(to: "Ship it")
    await harness.model.sendAgain(item.id)
    #expect(harness.texts == 1, "not while the receipt can still be looked up")
    harness.reconnect()
    await harness.settle()
    let original = item.requestId
    await harness.model.sendAgain(item.id)
    #expect(item.state == .delivered && harness.texts == 2)
    #expect(harness.client.requestIds == [original, original], "a host that wrote the first one does not write again")
  }

  @Test func sendAgainAfterAPartialWriteUsesANewRequest() async throws {
    let harness = make()
    harness.client.nextError = .server(WireError(code: .adapterFailed, message: "Paste stopped", noSessionInput: false))
    harness.model.draft = "Ship it"
    await harness.model.send()
    let item = try #require(harness.model.outbox.first)
    #expect(item.isUnknown && harness.lookups == 0)
    await harness.model.sendAgain(item.id)
    #expect(item.state == .delivered && Set(harness.client.requestIds).count == 2)
  }

  @Test func dismissKeepsTheTextWithinReachUntilTheNextSend() async throws {
    let harness = make()
    let model = harness.model
    let item = try await harness.loseAnswer(to: "Ship it")
    model.draft = "Something else"
    model.dismissOutgoing(item.id)
    #expect(model.outbox.isEmpty && model.dismissedMessage?.item === item)
    model.undoDismiss()
    #expect(model.outbox.map(\.id) == [item.id] && model.persistedSends.map(\.id) == [item.id])
    #expect(model.dismissedMessage == nil && harness.texts == 1)

    // Undo continues the lookup that Dismiss ended.
    model.dismissOutgoing(item.id)
    harness.client.receiptKnown = true
    harness.reconnect()
    await harness.settle()
    #expect(harness.lookups == 0)
    model.undoDismiss()
    await harness.settle()
    #expect(item.state == .delivered)

    model.dismissOutgoing(item.id)
    #expect(model.dismissedMessage == nil, "a delivered message has nothing to lose")
  }

  @Test func dismissingAMessageThatWasNotSentCanBeUndone() async throws {
    let harness = make()
    harness.client.nextError = Self.refusal
    harness.model.draft = "Ship it"
    await harness.model.send()
    let item = try #require(harness.model.outbox.first)
    harness.model.dismissOutgoing(item.id)
    #expect(harness.model.outbox.isEmpty && harness.model.undecidedMessage == nil)
    harness.model.undoDismiss()
    #expect(harness.model.outbox.first?.draft == "Ship it" && item.canRetry && harness.texts == 1)
  }

  @Test func onlyAnOutcomeOrTheUserRemovesAnUnsentOrUncheckedMessage() {
    let sentAt = Date(timeIntervalSince1970: 1_800_000_000)
    let later = sentAt.addingTimeInterval(48 * 3600)
    let host = [TranscriptEntry(id: "a", role: .assistant, text: "Later", timestamp: later)]
    let item = OutgoingMessage(draft: "Ship it", files: [], interrupt: false, existingIDs: [])
    item.sentAt = sentAt
    item.canCheckReceipt = true
    for state in [OutgoingMessage.State.unconfirmed, .failed] {
      item.state = state
      #expect(!item.isStale(hostEntries: host, now: later), "\(state)")
    }
    item.state = .unconfirmed
    item.unknownReceipts = OutgoingMessage.maxUnknownReceipts
    #expect(item.isStale(hostEntries: host, now: later))
  }

  // MARK: - What the bubble says

  @Test func eachStateHasItsOwnOutcome() {
    let item = OutgoingMessage(draft: "Ship it", files: [], interrupt: false, existingIDs: [])
    let now = item.sentAt
    func outcome(_ state: OutgoingMessage.State, live: Bool = true, after: TimeInterval = 0) -> DeliveryOutcome {
      DeliveryOutcome(state, message: item, isLive: live, now: now.addingTimeInterval(after))
    }
    #expect(outcome(.sending) == .sending)
    #expect(outcome(.sending, after: OutgoingMessage.slowSendDelay) == .stillSending)
    #expect(outcome(.sending, live: false) == .waitingToSend)
    #expect(outcome(.delivered, live: false) == .delivered)
    #expect(outcome(.unconfirmed) == .unknown)
    item.state = .unconfirmed
    item.canCheckReceipt = true
    #expect(outcome(.unconfirmed) == .checking)
    #expect(outcome(.unconfirmed, live: false) == .waitingToCheck)
    #expect(outcome(.failed) == .notSent)
    item.upload = UploadProgress(status: "Uploading 1 of 2…", fraction: 0.2)
    #expect(outcome(.sending) == .uploading("Uploading 1 of 2…"))
    #expect(outcome(.sending, live: false) == .waitingToSend, "an upload that waits says so")
    let working = [DeliveryOutcome.sending, .uploading("Uploading 1 of 2…"), .stillSending, .checking]
    #expect(working.allSatisfy { $0.isWorking && !$0.isProblem })
    #expect([DeliveryOutcome.notSent, .unknown].allSatisfy { $0.isProblem && !$0.isWorking })
  }
}
