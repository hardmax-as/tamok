import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// What stays true about a message that was not sent, whichever way it was written and whatever changed since.
@Suite(.timeLimit(.minutes(5)))
struct UnsentMessageTests {
  @Test func aMirroredDraftAndStopNameTheirConversationAfterLeavingTheApp() async {
    for interrupts in [false, true] {
      let (model, client) = LiveTypingModelTests().make(state: interrupts ? .working : .idle)
      if !interrupts {
        model.editDraft("Look")
        await model.settleLiveTyping()
        model.attach(name: "a.jpg", data: Data([1]))
        client.beforeUpload = { _ in model.appIsActive = false }
        await model.send()
        guard case .submitLive = client.calls.last else {
          Issue.record("live typing is on")
          return
        }
      } else {
        model.draft = "Look"
        model.backgroundTime = InBackground()
        await model.stop()
      }
      #expect(model.outbox.first?.state == .delivered)
      #expect(client.recipients.last??.agent == "claude", "the host checks who gets it")
    }
  }

  /// The time ran out while the text was on its way; the host then says why it refused.
  @Test func theHostsReasonWinsOverThePause() async throws {
    let harness = BackgroundSendTests().make()
    let model = harness.model
    model.draft = "Look"
    harness.client.beforeTextReceipt = { _ in
      harness.background.expire()
      harness.client.nextError = .closed
    }
    await model.send()
    let item = try #require(model.outbox.first)
    #expect(item.expired && item.awaitsReceipt)
    harness.client.nextError = .server(TextRecipient.replaced)
    await model.lookUpReceipt(item)
    #expect(item.canRetry && item.receiptRefusal == TextRecipient.replaced.message)
  }

  @Test func editNeverPutsTheSameFileInTheComposerTwice() async throws {
    let (model, client) = SessionDetailModelTests().make(permission: nil)
    model.draft = "Look"
    model.attach(name: "a.jpg", data: Data([1]))
    client.nextError = .notConnected
    await model.send()
    let item = try #require(model.outbox.first)
    // As a draft from an earlier version left it.
    model.attachments = item.files
    model.draft = "Look here"
    model.editOutgoing(item.id)
    #expect(model.attachments.map(\.id) == item.files.map(\.id) && model.draft == "Look\n\nLook here")
    let twice = OutgoingMessage(draft: "", files: item.files + item.files, interrupt: false, existingIDs: [])
    #expect(twice.localFiles.count == 1, "a message saved that way still opens")
  }

  private struct Refused {
    let model: SessionDetailModel
    let client: FakeHostClient
    let item: OutgoingMessage

    func retry() async {
      await model.retry(item.id)
    }
  }

  /// A message with a file saved in the repository, refused once.
  private func refusedAfterSave() async throws -> Refused {
    let (model, client) = SessionDetailModelTests().make(permission: nil)
    model.draft = "Implement this"
    model.attach(name: "notes.md", data: Data("hi".utf8))
    model.attachments[0].repositoryPath = "attachments/notes.md"
    model.attachments[0].repositoryTarget = .init(folder: "/dev/app", identity: "one")
    client.beforeTextReceipt = { _ in
      client.nextError = .server(WireError(code: .refused, message: "Busy", noSessionInput: true))
    }
    await model.send()
    client.beforeTextReceipt = nil
    return try Refused(model: model, client: client, item: #require(model.outbox.first))
  }

  private func saves(_ client: FakeHostClient) -> Int {
    client.calls.count {
      if case .store = $0 {
        true
      } else {
        false
      }
    }
  }

  /// The agent may edit the saved copy at once, and the host refuses to save over it.
  @Test func aChangedRepositoryCopyStaysTheOneTheMessageNames() async throws {
    let refused = try await refusedAfterSave()
    let (client, item) = (refused.client, refused.item)
    client.deletedFiles = ["/dev/app/attachments/notes.md"]
    client.storeErrors = [.server(WireError(code: .refused, message: "The attachment has changed"))]
    await refused.retry()
    #expect(item.state == .delivered && client.uploadedBytes.count == 1)
    #expect(client.calls.last == .text("Implement this\n/dev/app/attachments/notes.md", "s1"))
  }

  @Test func aDeletedRepositoryCopyIsSavedAgain() async throws {
    let refused = try await refusedAfterSave()
    let (client, item) = (refused.client, refused.item)
    client.deletedFiles = ["/dev/app/attachments/notes.md"]
    await refused.retry()
    #expect(item.state == .delivered && client.uploadedBytes.count == 1 && saves(client) == 2)
  }

  @Test func aDropDuringTheFileCheckOnlyDelaysTheRetry() async throws {
    let refused = try await refusedAfterSave()
    let (client, item) = (refused.client, refused.item)
    client.fileCheckErrors = [.closed]
    var waits = 0
    client.whileWaiting = { waits += 1 }
    await refused.retry()
    #expect(item.state == .delivered && waits == 1 && client.uploadedBytes.count == 1)
  }

  /// Stop in the system's progress view, or the end of the background time.
  @Test func theEndOfTheTimeStopsTheFileOnItsWay() async throws {
    let harness = BackgroundSendTests().make()
    var cancelled: Bool?
    harness.model.attach(name: "a.jpg", data: Data([1]))
    harness.client.beforeUpload = { _ in
      harness.background.expire()
      cancelled = Task.isCancelled
      harness.client.nextError = .notConnected
    }
    await harness.model.send()
    let item = try #require(harness.model.outbox.first)
    #expect(cancelled == true && item.canRetry && item.receiptRefusal == OutgoingMessage.expiredMessage)
    #expect(!harness.model.isSending, "the next message can go out")
  }

  @Test func theOtherTabsPointToAMessageThatNeedsADecision() async {
    let (model, client) = SessionDetailModelTests().make(permission: nil)
    #expect(!model.hasNotice)
    model.draft = "One"
    client.nextError = .notConnected
    await model.send()
    #expect(model.hasNotice && model.undecidedMessage?.canRetry == true)
    model.draft = "Two"
    client.nextError = .server(WireError(code: .adapterFailed, message: "Paste stopped"))
    await model.send()
    #expect(model.undecidedMessage?.draft == "Two" && model.undecidedMessage?.isUnknown == true)
  }
}

private final class InBackground: BackgroundTime, BackgroundTimeTask {
  let isInBackground = true

  func begin(uploads _: Bool, expired _: @escaping @MainActor @Sendable () -> Void) -> any BackgroundTimeTask {
    self
  }

  func report(_: Double, status _: String) {}
  func end(delivered _: Bool) {}
}
