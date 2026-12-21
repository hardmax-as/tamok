import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// The user leaves the app while files upload, and the text goes out minutes later.
extension BackgroundSendTests {
  private func leaveDuringUpload(_ harness: Harness, change: @escaping (inout SessionSummary) -> Void) async throws
    -> OutgoingMessage
  {
    var row = try #require(harness.model.session)
    row.agentSessionID = "one"
    row.terminalInstance = UUID()
    harness.model.store.apply(.sessionUpdated(seq: 2, session: row))
    for name in ["a.jpg", "b.jpg", "c.jpg", "d.jpg"] {
      harness.model.attach(name: name, data: Data([1, 2, 3]))
    }
    harness.model.draft = "Look"
    harness.client.beforeUpload = { name in
      guard name == "b.jpg" else { return }
      harness.model.appIsActive = false
      change(&row)
      harness.model.store.apply(.sessionUpdated(seq: 3, session: row))
    }
    await harness.model.send()
    harness.client.beforeUpload = nil
    return try #require(harness.model.outbox.first)
  }

  private func texts(_ harness: Harness) -> Int {
    harness.client.calls.count {
      if case .text = $0 {
        true
      } else {
        false
      }
    }
  }

  @Test func leavingDuringAFourFileUploadSendsOnceToTheSameConversation() async throws {
    let harness = make()
    let item = try await leaveDuringUpload(harness) { row in
      // Time passes, and the host issues another revision or none at all.
      row.updatedAt += 600
      row.title = "Another title"
      row.broadcastRevision = UUID()
    }
    #expect(item.state == .delivered && texts(harness) == 1)
    #expect(harness.client.uploadedBytes.count == 4)
    #expect(harness.client.recipients.first??.agentSessionID == "one", "the host checks it again when it types")
  }

  @Test func anAgentThatStartedWorkingStillTakesTheMessage() async throws {
    let harness = make()
    let item = try await leaveDuringUpload(harness) { $0.state = .working }
    #expect(item.state == .delivered && texts(harness) == 1)
  }

  @Test func aPromptThatOpenedMeanwhileIsNeverAnswered() async throws {
    let harness = make()
    let item = try await leaveDuringUpload(harness) { row in
      row.state = .needsYou(reason: .permission)
      row.pendingPermission = SessionDetailModelTests.permission
    }
    #expect(item.state == .failed && texts(harness) == 0)
    #expect(item.receiptRefusal == "The agent is waiting for an answer. Answer it, then tap Retry.")
    #expect(!harness.model.canDeliverNow, "Retry waits for the answer")

    var row = try #require(harness.model.session)
    row.state = .idle
    row.pendingPermission = nil
    harness.model.store.apply(.sessionUpdated(seq: 4, session: row))
    harness.model.appIsActive = true
    await harness.model.retry(item.id)
    #expect(item.state == .delivered && texts(harness) == 1)
    #expect(harness.client.uploadedBytes.count == 4, "the files are not uploaded again")
  }

  @Test func anotherConversationGetsNothingUntilTheUserRetries() async throws {
    let harness = make()
    let item = try await leaveDuringUpload(harness) { $0.agentSessionID = "two" }
    #expect(item.state == .failed && texts(harness) == 0)
    #expect(item.receiptRefusal == TextRecipient.replaced.message)
    harness.model.appIsActive = true
    await harness.model.retry(item.id)
    #expect(item.state == .delivered, "the tap on Retry chose the conversation on screen")
  }

  @Test func aSendThatNeverLeftTheAppIsNotBoundToAConversation() async {
    let harness = make()
    harness.model.draft = "Now"
    await harness.model.send()
    #expect(harness.client.recipients == [nil])
  }

  @Test func aConnectionThatDropsAfterTheUploadOnlyDelaysTheText() async {
    let harness = make()
    harness.model.attach(name: "a.jpg", data: Data([1]))
    harness.client.beforeUpload = { _ in harness.model.store.setConnection(.reconnecting(since: .now, attempt: 1)) }
    var waits = 0
    harness.client.whileWaiting = {
      waits += 1
      harness.model.store.setConnection(.live, liveID: UUID())
    }
    await harness.model.send()
    #expect(waits == 1 && harness.model.outbox.first?.state == .delivered)
  }
}

/// A file the host has is not uploaded twice.
extension BackgroundSendTests {
  private func refusedAfterUpload(_ harness: Harness) async throws -> OutgoingMessage {
    harness.model.attach(name: "a.jpg", data: Data([1]))
    harness.model.attach(name: "b.jpg", data: Data([2]))
    harness.model.draft = "Look"
    harness.client.beforeTextReceipt = { _ in
      harness.client.nextError = .server(WireError(code: .refused, message: "Busy", noSessionInput: true))
    }
    await harness.model.send()
    harness.client.beforeTextReceipt = nil
    let item = try #require(harness.model.outbox.first)
    #expect(item.canRetry && harness.client.uploadedBytes.count == 2)
    return item
  }

  @Test func anEditedMessageReusesTheFilesTheHostHas() async throws {
    let harness = make()
    let item = try await refusedAfterUpload(harness)
    harness.model.draft = "And this"
    harness.model.editOutgoing(item.id)
    #expect(harness.model.outbox.isEmpty && harness.model.draft == "Look\n\nAnd this")
    #expect(harness.model.attachments.map(\.name) == ["a.jpg", "b.jpg"])
    await harness.model.send()
    #expect(harness.client.uploadedBytes.count == 2)
    #expect(harness.client.fileChecks == ["/host/attachments/a.jpg", "/host/attachments/b.jpg"])
    #expect(harness.client.calls.last
      == .text("Look\n\nAnd this\n/host/attachments/a.jpg\n/host/attachments/b.jpg", "s1"))
  }

  @Test func sendingAnUnknownMessageAgainKeepsItsFiles() async throws {
    let harness = make()
    harness.model.attach(name: "a.jpg", data: Data([1]))
    harness.model.draft = "Look"
    harness.client.beforeTextReceipt = { _ in
      harness.client.nextError = .server(WireError(code: .adapterFailed, message: "Paste stopped"))
    }
    await harness.model.send()
    harness.client.beforeTextReceipt = nil
    let item = try #require(harness.model.outbox.first)
    #expect(item.isUnknown)
    await harness.model.sendAgain(item.id)
    #expect(item.state == .delivered && harness.client.uploadedBytes.count == 1)
    #expect(harness.client.calls.last == .text("Look\n/host/attachments/a.jpg", "s1"))
  }

  @Test func onlyAFileTheHostDeletedIsUploadedAgain() async throws {
    let harness = make()
    let item = try await refusedAfterUpload(harness)
    harness.client.deletedFiles = ["/host/attachments/b.jpg"]
    await harness.model.retry(item.id)
    #expect(item.state == .delivered)
    #expect(harness.client.uploadedBytes == [Data([1]), Data([2]), Data([2])])
  }

  @Test func editKeepsEverythingWhenTheComposerHasTooManyFiles() async throws {
    let harness = make()
    let item = try await refusedAfterUpload(harness)
    for index in 1 ..< WireLimits.maxAttachmentsPerMessage {
      harness.model.attach(name: "\(index).png", data: Data([9]))
    }
    harness.model.editOutgoing(item.id)
    #expect(harness.model.outbox.map(\.id) == [item.id] && harness.model.errorMessage != nil)
    #expect(harness.model.attachments.count == WireLimits.maxAttachmentsPerMessage - 1)
  }
}

/// The system's two kinds of background time, as one task.
@Suite(.timeLimit(.minutes(1)))
struct SystemBackgroundTaskTests {
  private final class LongTask: LongRunningTask {
    let progress = Progress()
    var subtitle = ""
    var completed: Bool?

    func updateTitle(_: String, subtitle: String) {
      self.subtitle = subtitle
    }

    func setTaskCompleted(success: Bool) {
      completed = success
    }
  }

  private final class Expiry {
    var times = 0
  }

  private func make(appIsActive: Bool = false) -> (SystemBackgroundTask, Expiry) {
    let expiry = Expiry()
    return (SystemBackgroundTask(expired: { expiry.times += 1 }, appIsActive: { appIsActive }), expiry)
  }

  @Test func theShortTimeAloneEndsTheSend() {
    let (task, expiry) = make()
    task.shortTimeExpired()
    task.shortTimeExpired()
    #expect(expiry.times == 1)
  }

  @Test func aLongTaskOutlivesTheShortTimeAndShowsProgress() {
    let (task, expiry) = make()
    let long = LongTask()
    task.report(0.25, status: "Uploading 1 of 4…")
    task.longTimeStarted(long)
    #expect(long.progress.fractionCompleted == 0.25 && long.subtitle == "Uploading 1 of 4…")
    task.shortTimeExpired()
    task.report(0.5, status: "Uploading 2 of 4…")
    #expect(expiry.times == 0 && long.progress.fractionCompleted == 0.5)
    task.end(delivered: true)
    #expect(long.completed == true && long.progress.fractionCompleted == 1)
    task.longTimeExpired()
    #expect(expiry.times == 0 && long.completed == true)
  }

  @Test func stoppingTheLongTaskStopsTheSend() {
    let (task, expiry) = make()
    let long = LongTask()
    task.longTimeStarted(long)
    task.longTimeExpired()
    #expect(expiry.times == 1 && long.completed == false)
  }

  @Test func losingTheLongTaskWithTheAppInFrontChangesNothing() {
    let (task, expiry) = make(appIsActive: true)
    let long = LongTask()
    task.longTimeStarted(long)
    task.longTimeExpired()
    #expect(expiry.times == 0 && long.completed == false)
    task.shortTimeExpired()
    #expect(expiry.times == 1, "the short time still counts")
  }

  @Test func aLongTaskThatStartsAfterTheSendIsCompletedAtOnce() {
    let (task, expiry) = make()
    let long = LongTask()
    task.end(delivered: true)
    task.longTimeStarted(long)
    #expect(long.completed == true && expiry.times == 0)
  }
}
