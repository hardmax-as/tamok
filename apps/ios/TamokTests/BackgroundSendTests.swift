import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// iOS's background time, faked: it records each task, and `expire()` does what iOS does when the time runs out.
final class FakeBackgroundTime: BackgroundTime {
  final class FakeTask: BackgroundTimeTask {
    let expired: @MainActor @Sendable () -> Void
    let isInBackground = false
    private(set) var ended = false

    init(expired: @escaping @MainActor @Sendable () -> Void) {
      self.expired = expired
    }

    func end() {
      ended = true
    }
  }

  private(set) var names: [String] = []
  private(set) var tasks: [FakeTask] = []

  var active: Int {
    tasks.count { !$0.ended }
  }

  func begin(_ name: String, expired: @escaping @MainActor @Sendable () -> Void) -> any BackgroundTimeTask {
    names.append(name)
    let task = FakeTask(expired: expired)
    tasks.append(task)
    return task
  }

  /// The time is up: each open task's handler runs, and the task ends.
  func expire() {
    for task in tasks where !task.ended {
      task.expired()
      task.end()
    }
  }
}

/// Composer delivery across a foreground transition or an expired background task.
@Suite(.timeLimit(.minutes(5)))
struct BackgroundSendTests {
  struct Harness {
    let model: SessionDetailModel
    let client: FakeHostClient
    let background = FakeBackgroundTime()
  }

  func make(live: Bool = false) -> Harness {
    let (model, client) = live ? LiveTypingModelTests().make() : SessionDetailModelTests().make(permission: nil)
    let harness = Harness(model: model, client: client)
    model.backgroundTime = harness.background
    return harness
  }

  @Test func aShortSendStartedJustBeforeLeavingTheAppIsDelivered() async throws {
    let harness = make()
    harness.model.draft = "Ship it"
    harness.client.beforeTextReceipt = { _ in
      // The user leaves the app while the write waits for its receipt: the background task keeps the app running.
      #expect(harness.background.active == 1)
    }
    await harness.model.send()
    let item = try #require(harness.model.outbox.first)
    #expect(item.state == .delivered)
    #expect(harness.client.calls == [.text("Ship it", "s1")])
    #expect(harness.background.names == ["Send message"])
    #expect(harness.background.active == 0, "the task ends with the send")
  }

  @Test func theUploadsAndTheTextRunInsideOneBackgroundTask() async {
    let harness = make()
    harness.model.attach(name: "a.jpg", data: Data([1]))
    harness.model.attach(name: "b.jpg", data: Data([2]))
    var active: [Int] = []
    harness.client.beforeUpload = { _ in active.append(harness.background.active) }
    harness.client.beforeTextReceipt = { _ in active.append(harness.background.active) }
    await harness.model.send()
    #expect(active == [1, 1, 1])
    #expect(harness.background.tasks.count == 1 && harness.background.active == 0)
  }

  @Test func timeRunningOutMidUploadEndsAsNotSentAndRetryFinishesWithoutRepeating() async throws {
    let harness = make()
    harness.model.attach(name: "a.jpg", data: Data([1]))
    harness.model.attach(name: "b.jpg", data: Data([2, 2]))
    harness.model.draft = "Look"
    harness.client.beforeUpload = { _ in harness.background.expire() }
    await harness.model.send()
    let item = try #require(harness.model.outbox.first)
    #expect(item.state == .failed && item.canRetry)
    #expect(harness.client.calls == [.upload("a.jpg", 1, "s1")], "nothing more goes out once the time is up")
    #expect(item.paths == ["/host/attachments/a.jpg"])
    #expect(harness.model.attachments.map(\.name) == ["a.jpg", "b.jpg"], "the files are kept")
    #expect(harness.model.draft == "Look")
    #expect(harness.model.errorMessage == OutgoingMessage.expiredMessage)
    #expect(harness.background.active == 0)

    harness.client.beforeUpload = nil
    await harness.model.retry(item.id)
    #expect(harness.client.calls == [
      .upload("a.jpg", 1, "s1"),
      .upload("b.jpg", 2, "s1"),
      .text("Look\n/host/attachments/a.jpg\n/host/attachments/b.jpg", "s1"),
    ], "the first file is not uploaded again, and the text goes out once")
    #expect(item.state == .delivered && harness.model.outbox.count == 1)
    #expect(harness.model.attachments.isEmpty && harness.model.draft.isEmpty)
    #expect(harness.model.errorMessage == nil)
  }

  @Test(arguments: [true, false])
  func uncertainSendChecksReceiptWithoutAnotherWrite(known: Bool) async throws {
    let harness = make()
    harness.model.draft = "Once"
    harness.client.beforeTextReceipt = { _ in
      harness.background.expire()
      harness.client.nextError = .transport("socket closed")
    }
    await harness.model.send()
    let item = try #require(harness.model.outbox.first)
    #expect(item.state == .unconfirmed && item.canCheckReceipt)
    #expect(harness.model.draft.isEmpty)
    harness.client.receiptKnown = known
    await harness.model.lookUpReceipt(item)
    #expect(harness.client.calls == [.text("Once", "s1"), .receipt(item.requestId)])
    #expect(item.state == (known ? .delivered : .unconfirmed))
  }

  @Test(arguments: [WireErrorCode.stalePrompt, .refused, .tooLarge, .unknownSession, .notSupported], [true, false])
  func cachedRefusalOffersTheDraftWithoutWriting(code: WireErrorCode, hasNewDraft: Bool) async throws {
    let harness = make()
    let model = harness.model
    let client = harness.client
    let text = code == .tooLarge ? String(repeating: "x", count: 1024) : "Once"
    model.draft = text
    if code != .tooLarge {
      model.attach(name: "a.jpg", data: Data([1]))
    }
    let files = model.attachments
    client.beforeTextReceipt = { _ in
      model.appIsActive = false
      client.nextError = .transport("lost reply")
    }
    await model.send()
    model.appIsActive = true
    let item = try #require(model.outbox.first)
    let original = item.requestId
    let sendCalls = client.calls
    #expect(item.state == .unconfirmed && model.attachments.isEmpty)
    if hasNewDraft {
      model.draft = "Another message"
    }
    let refusal = ConnectionError.server(WireError(code: code, message: "Review the prompt.", noSessionInput: true))
    client.nextError = refusal
    await model.lookUpReceipt(item)
    #expect(client.calls == sendCalls + [.receipt(original)])
    #expect(item.state == (code == .stalePrompt ? .needsAttention : .failed))
    #expect(item.receiptRefusal == refusal.message)
    #expect(item.requestId != original && !item.canCheckReceipt)
    #expect(item.canRetry == (code != .stalePrompt))
    #expect(model.draft == (hasNewDraft ? "Another message" : text))
    #expect(model.attachments == (hasNewDraft ? [] : files))
    #expect(item.files == files)
  }

  @Test func lostStopReplyWithDeliveredEscapeRemainsUnconfirmed() async throws {
    let harness = SessionViewModelTests().make()
    let model = harness.model
    let client = harness.client
    model.draft = "Once"
    client.nextError = .timeout
    await model.stop()
    let item = try #require(model.outbox.first)
    let original = item.requestId
    let reason = "Escape was sent. Check the session before sending again."
    client.nextError = .server(WireError(code: .refused, message: reason, noSessionInput: false))
    await model.lookUpReceipt(item)
    #expect(item.state == .unconfirmed && !item.canRetry && item.receiptRefusal == reason)
    #expect(item.requestId == original && model.draft.isEmpty)
    await model.retry(item.id)
    #expect(client.calls == [.interrupt("Once", "s1"), .receipt(original)])
  }

  @Test(arguments: [
    ConnectionError.notConnected,
    .server(WireError(code: .unauthorized, message: "Unpaired")),
    .server(WireError(code: .adapterFailed, message: "Unknown, check the session")),
    .server(WireError(code: .refused, message: "Possibly partial")),
    .server(WireError(code: .unknownSession, message: "No such session")),
  ])
  func inconclusiveReceiptLeavesTheOriginalSendUnknown(error: ConnectionError) async throws {
    let harness = make()
    harness.model.draft = "Once"
    harness.client.beforeTextReceipt = { _ in harness.client.nextError = .timeout }
    await harness.model.send()
    let item = try #require(harness.model.outbox.first)
    let original = item.requestId
    harness.client.nextError = error
    await harness.model.lookUpReceipt(item)
    #expect(harness.client.calls == [.text("Once", "s1"), .receipt(original)])
    #expect(item.state == .unconfirmed && item.canCheckReceipt && item.requestId == original)
    #expect(item.receiptRefusal == nil && harness.model.draft.isEmpty)
  }

  @Test(arguments: [true, false])
  func backgroundContinuationUsesOriginalPromptOrStops(offersPrompt: Bool) async throws {
    let harness = make()
    let revision = UUID()
    var row = try #require(harness.model.session)
    row.broadcastRevision = offersPrompt ? revision : nil
    harness.model.store.apply(.sessionUpdated(seq: 2, session: row))
    harness.model.attach(name: "a.jpg", data: Data([1]))
    harness.model.draft = "Look"
    harness.client.beforeUpload = { _ in
      harness.model.appIsActive = false
      harness.model.appIsActive = true // Returning during the upload still requires the original revision.
      row.broadcastRevision = UUID()
      harness.model.store.apply(.sessionUpdated(seq: 3, session: row))
    }
    await harness.model.send()
    let item = try #require(harness.model.outbox.first)
    #expect(item.state == .needsAttention && !item.canRetry)
    #expect(harness.model.draft == "Look")
    let upload = FakeHostClient.Call.upload("a.jpg", 1, "s1")
    #expect(harness.client.calls == (offersPrompt ? [upload, .guarded(revision)] : [upload]))
  }

  @Test func aHostAnswerIsFinalForItsRequestID() async throws {
    let harness = make()
    harness.model.draft = "Once"
    harness.client.nextError = .server(WireError(code: .refused, message: "Not now", noSessionInput: true))
    await harness.model.send()
    let item = try #require(harness.model.outbox.first)
    #expect(item.state == .failed)
    await harness.model.retry(item.id)
    #expect(item.state == .delivered)
    #expect(harness.client.requestIds.count == 2)
    #expect(harness.client.requestIds[0] != harness.client.requestIds[1], "the host keeps its refusal for the first ID")
  }

  @Test func aPossiblyPartialWriteIsNotResentEvenAfterTheAppWasSuspended() async throws {
    let harness = make()
    harness.model.draft = "Once"
    harness.client.beforeTextReceipt = { _ in
      harness.background.expire()
      harness.client.nextError = .server(WireError(code: .adapterFailed, message: "Paste stopped"))
    }
    await harness.model.send()
    let item = try #require(harness.model.outbox.first)
    #expect(item.state == .unconfirmed && !item.canCheckReceipt && !item.canRetry)
    await harness.model.retry(item.id)
    #expect(harness.client.calls == [.text("Once", "s1")])
  }
}
