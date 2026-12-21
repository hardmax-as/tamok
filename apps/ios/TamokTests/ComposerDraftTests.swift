import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct ComposerDraftTests {
  private func storage(_ root: URL, host: String = "mac-one", session: String = "s1") -> ComposerDraftStore {
    ComposerDraftStore(root: root, key: HostSessionKey(hostId: host, sessionId: session))
  }

  @Test func navigationAndRelaunchKeepTheExactDraftAndPhotoUntilSend() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let original = "  Review this photo\nplease 🐈  "
    let photo = Data([0xFF, 0xD8, 0xFF, 0x00, 0x88, 0xFF, 0xD9])
    let disk = storage(root)
    let (first, _) = SessionDetailModelTests().make(permission: nil, draftStore: disk)
    first.draft = original
    first.attach(name: "original.jpg", data: photo)
    let id = try #require(first.attachments.first?.id)
    first.closeComposer()
    await first.disappear()

    let (reopened, _) = SessionDetailModelTests().make(permission: nil, draftStore: storage(root))
    #expect(reopened.draft == original)
    #expect(reopened.attachments.first?.id == id)
    #expect(reopened.attachments.first?.data == photo)
    for other in [storage(root, host: "mac-two"), storage(root, session: "s2")] {
      let (isolated, _) = SessionDetailModelTests().make(permission: nil, draftStore: other)
      #expect(isolated.draft.isEmpty && isolated.attachments.isEmpty)
    }

    let (relaunched, client) = SessionDetailModelTests().make(permission: nil, draftStore: storage(root))
    #expect(relaunched.draft == original)
    #expect(relaunched.attachments.first?.data == photo)
    await relaunched.send()
    #expect(client.uploadedBytes == [photo])
    #expect(relaunched.draft.isEmpty && relaunched.attachments.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: disk.directory.appending(path: id.uuidString).path))
    let (afterSend, _) = SessionDetailModelTests().make(permission: nil, draftStore: storage(root))
    #expect(afterSend.draft.isEmpty && afterSend.attachments.isEmpty)
  }

  @Test func failedUploadKeepsItsBytesUntilTheMessageIsDismissed() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let disk = storage(root)
    let (first, client) = SessionDetailModelTests().make(permission: nil, draftStore: disk)
    first.draft = "Try once more"
    first.attach(name: "photo.png", data: Data([1, 2, 3, 4]))
    client.nextError = .notConnected
    await first.send()
    let (reopened, _) = SessionDetailModelTests().make(permission: nil, draftStore: storage(root))
    let item = try #require(reopened.outbox.first)
    #expect(item.state == .failed && item.canRetry && item.draft == "Try once more")
    #expect(item.files.first?.data == Data([1, 2, 3, 4]))
    #expect(reopened.draft.isEmpty && reopened.attachments.isEmpty)
    reopened.dismissOutgoing(item.id)
    #expect(!FileManager.default.fileExists(atPath: disk.directory.path))
  }

  @Test func interruptedUploadRestoresTheOriginalBytesAndReceiptChecksNeverResubmit() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let (first, client) = SessionDetailModelTests().make(permission: nil, draftStore: storage(root))
    let photo = Data([4, 5, 6])
    first.draft = "First photo"
    first.attach(name: "photo.png", data: photo)
    client.beforeUpload = { _ in
      let (relaunch, _) = SessionDetailModelTests().make(permission: nil, draftStore: storage(root))
      let interrupted = relaunch.outbox.first
      #expect(interrupted?.canRetry == true && interrupted?.draft == "First photo")
      #expect(interrupted?.files.first?.data == photo)
      #expect(interrupted?.receiptRefusal == OutgoingMessage.closedMessage)
    }
    client.beforeTextReceipt = { _ in client.nextError = .timeout }
    await first.send()
    let (reopened, receiptClient) = SessionDetailModelTests().make(permission: nil, draftStore: storage(root))
    let item = try #require(reopened.outbox.first)
    #expect(item.state == .unconfirmed)
    #expect(reopened.draft.isEmpty)
    #expect(item.files.first?.data == photo)
    receiptClient.receiptKnown = true
    await reopened.lookUpReceipt(item)
    #expect(receiptClient.calls == [.receipt(item.requestId)])
    #expect(item.state == .delivered)
  }

  @Test func laterTextEchoDoesNotJumpAheadOfThePhotoWaitingForItsEcho() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let (model, client) = SessionDetailModelTests().make(permission: nil, draftStore: storage(root))
    let minute = Date(timeIntervalSince1970: 1_800_000_000)
    model.deliveryNow = { minute.addingTimeInterval(10) }
    model.draft = "First photo"
    model.attach(name: "photo.png", data: Data([1, 2]))
    client.beforeUpload = { _ in
      model.draft = "Later text"
      #expect(model.transcript.map(\.text) == ["First photo"])
    }
    client.beforeTextReceipt = { _ in client.nextError = .timeout }
    await model.send()
    let first = try #require(model.outbox.first)
    #expect(model.draft == "Later text")
    client.beforeTextReceipt = nil
    model.deliveryNow = { minute.addingTimeInterval(20) }
    await model.send()
    let second = try #require(model.outbox.last)
    let later = TranscriptEntry(
      id: "later", role: .user, text: "Later text", timestamp: minute.addingTimeInterval(21)
    )
    #expect(first.state == .unconfirmed && second.state == .delivered)
    #expect(model.transcript.map(\.id) == [first.id, second.id])
    model.store.apply(.transcript(sessionId: "s1", entries: [later], replace: false))
    model.reconcile()
    #expect(model.transcript.map(\.id) == [first.id, "later"])

    // The earlier receipt resolves only after the later message has echoed.
    client.receiptKnown = true
    await model.lookUpReceipt(first)
    #expect(first.state == .delivered)
    #expect(model.transcript.map(\.id) == [first.id, "later"])
    let (reopened, _) = SessionDetailModelTests().make(permission: nil, draftStore: storage(root))
    reopened.store.apply(.transcript(sessionId: "s1", entries: [later], replace: true))
    #expect(reopened.transcript.map(\.text).last == "Later text")
    let earlier = TranscriptEntry(
      id: "earlier", role: .user, text: "[Image #1]First photo", timestamp: minute.addingTimeInterval(11)
    )
    reopened.store.apply(.transcript(sessionId: "s1", entries: [earlier], replace: false))
    reopened.reconcile()
    #expect(reopened.transcript.map(\.id) == ["earlier", "later"])
    #expect(reopened.outbox.isEmpty, "only durable host-row ordering remains")
    let (history, _) = SessionDetailModelTests().make(permission: nil, draftStore: storage(root))
    history.store.apply(.transcript(sessionId: "s1", entries: [later, earlier], replace: true))
    #expect(history.transcript.map(\.id) == ["earlier", "later"])
    history.store.apply(.transcript(sessionId: "s1", entries: [earlier, later], replace: true))
    #expect(history.transcript.map(\.id) == ["earlier", "later"])
  }
}

extension ComposerDraftTests {
  @Test func receiptRefusalWithSameCaptionAndDifferentPhotoKeepsBothIdentities() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let (model, client) = SessionDetailModelTests().make(permission: nil, draftStore: storage(root))
    model.draft = "Look"
    model.attach(name: "same.png", data: Data([1, 2]))
    let first = try #require(model.attachments.first)
    client.beforeTextReceipt = { _ in client.nextError = .timeout }
    await model.send()
    let item = try #require(model.outbox.first)
    model.draft = "Look"
    model.attach(name: "same.png", data: Data([3, 4]))
    let second = try #require(model.attachments.first)
    client.nextError = .server(.init(code: .refused, message: "Nothing was sent", noSessionInput: true))
    await model.lookUpReceipt(item)

    let (reopened, _) = SessionDetailModelTests().make(permission: nil, draftStore: storage(root))
    let failed = try #require(reopened.outbox.first)
    #expect(failed.state == .failed && failed.canRetry)
    #expect(failed.files.map(\.id) == [first.id] && failed.files.first?.data == first.data)
    #expect(reopened.draft == "Look" && reopened.attachments == [second])
    #expect(first.id != second.id)
    #expect(failed.receiptRefusal == "Nothing was sent")
    #expect(failed.files.first?.stored?.file.path == "/host/attachments/same.png", "the host already has it")
  }

  @Test func refusedAndUncheckableMessagesRemainExplicitAfterRelaunch() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let (model, client) = SessionDetailModelTests().make(permission: nil, draftStore: storage(root))
    model.draft = "Check the prompt"
    client.nextError = .server(.init(code: .stalePrompt, message: "Prompt changed", noSessionInput: true))
    await model.send()
    let first = try #require(model.outbox.first)
    #expect(first.state == .failed)
    model.draft = "Another question"
    client.nextError = .server(.init(code: .adapterFailed, message: "May have been sent", noSessionInput: false))
    await model.send()
    let second = try #require(model.outbox.last)

    let (reopened, _) = SessionDetailModelTests().make(permission: nil, draftStore: storage(root))
    #expect(reopened.outbox.map(\.id) == [first.id, second.id])
    #expect(reopened.outbox.map(\.state) == [.failed, .unconfirmed])
    #expect(reopened.outbox.map(\.canRetry) == [true, false] && reopened.outbox.allSatisfy { !$0.canCheckReceipt })
    #expect(second.receiptRefusal == "The host could not deliver it to the terminal.")
    #expect(reopened.outbox.last?.receiptRefusal == second.receiptRefusal)
  }

  @Test func lostLiveTypingReceiptRetainsRequestIdentityWithoutResubmitting() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let (model, client) = LiveTypingModelTests().make(draftStore: storage(root))
    model.editDraft("A live draft")
    await model.settleLiveTyping()
    let mirroredID = model.liveDraft.id
    client.nextError = .timeout
    await model.send()
    let original = try #require(model.outbox.first)
    #expect(original.liveDraftID == mirroredID)
    #expect(original.state == .unconfirmed)
    let (reopened, receiptClient) = LiveTypingModelTests().make(draftStore: storage(root))
    let restored = try #require(reopened.outbox.first)
    #expect(restored.requestId == original.requestId)
    #expect(restored.liveDraftID == mirroredID && reopened.liveDraft.id == mirroredID)
    #expect(restored.awaitsReceipt && !restored.canRetry)
    receiptClient.receiptKnown = true
    await reopened.lookUpReceipt(restored)
    #expect(receiptClient.calls == [.receipt(original.requestId)])
    #expect(restored.state == .delivered && reopened.liveDraft.instance == nil)
  }

  /// An earlier version kept an unsent message in the composer as well as in its bubble, and had a state of its own for
  /// a changed prompt.
  @Test func aDraftFromAnEarlierVersionShowsAnUnsentMessageOnce() async throws {
    for edited in [false, true] {
      let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      let disk = storage(root)
      let (model, client) = SessionDetailModelTests().make(permission: nil, draftStore: disk)
      model.draft = "Look"
      model.attach(name: "a.png", data: Data([1, 2]))
      client.nextError = .notConnected
      await model.send()
      let manifest = disk.directory.appending(path: "draft.plist")
      var record = try #require(
        PropertyListSerialization.propertyList(from: Data(contentsOf: manifest), format: nil) as? [String: Any]
      )
      var sending = try #require(record["sending"] as? [[String: Any]])
      sending[0]["state"] = "needsAttention"
      sending[0]["promptRevision"] = UUID().uuidString
      record["restoredDraftID"] = sending[0]["id"]
      record["text"] = edited ? "Look here" : "Look"
      record["files"] = sending[0]["files"]
      record["sending"] = sending
      try PropertyListSerialization.data(fromPropertyList: record, format: .binary, options: 0).write(to: manifest)

      let (reopened, _) = SessionDetailModelTests().make(permission: nil, draftStore: storage(root))
      #expect(reopened.outbox.first?.canRetry == true && reopened.outbox.first?.draft == "Look")
      #expect(reopened.draft == (edited ? "Look here" : ""))
      #expect(reopened.attachments.count == (edited ? 1 : 0))
    }
  }

  @Test func attachmentSaveFailureRemainsVisible() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    // An ordinary file in place of the storage root prevents the attachment write.
    try Data([0]).write(to: root)
    let (model, _) = SessionDetailModelTests().make(permission: nil, draftStore: storage(root))
    model.attach(name: "photo.png", data: Data([1, 2]))
    #expect(model.errorMessage == "The draft could not be saved on this phone.")
    #expect(model.attachments.first?.data == Data([1, 2]))
  }
}

extension ComposerDraftTests {
  @Test(arguments: [false, true])
  func unresolvedOutcomeDoesNotRetainLaterDeliveredAttempts(uncheckable: Bool) async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let (model, client) = SessionDetailModelTests().make(permission: nil, draftStore: storage(root))
    let minute = Date(timeIntervalSince1970: 1_800_000_000)
    model.deliveryNow = { minute }
    model.draft = "Review this prompt"
    model.attach(name: "review.png", data: Data([1, 2, 3]))
    client.beforeTextReceipt = { _ in
      let error = uncheckable
        ? WireError(code: .adapterFailed, message: "Partial write", noSessionInput: false)
        : WireError(code: .stalePrompt, message: "Prompt changed", noSessionInput: true)
      client.nextError = .server(error)
    }
    await model.send()
    let unresolved = try #require(model.outbox.first)
    let state: OutgoingMessage.State = uncheckable ? .unconfirmed : .failed
    #expect(unresolved.state == state && !unresolved.canCheckReceipt)
    client.beforeTextReceipt = nil
    for index in 1 ... 3 {
      model.deliveryNow = { minute.addingTimeInterval(Double(index)) }
      model.draft = "Later message \(index)"
      await model.send()
      model.store.apply(.transcript(sessionId: "s1", entries: [
        TranscriptEntry(
          id: "echo-\(index)", role: .user, text: "Later message \(index)",
          timestamp: minute.addingTimeInterval(Double(index))
        ),
      ], replace: false))
      model.reconcile()
    }
    #expect(model.outbox.map(\.id) == [unresolved.id])
    #expect(model.deliveredOrder == ["echo-1", "echo-2", "echo-3"])
    let (reopened, _) = SessionDetailModelTests().make(permission: nil, draftStore: storage(root))
    #expect(reopened.outbox.map(\.id) == [unresolved.id])
    let restored = try #require(reopened.outbox.first)
    #expect(restored.state == state)
    #expect(!restored.canCheckReceipt && restored.canRetry == !uncheckable)
    #expect(restored.requestId == unresolved.requestId)
    #expect(restored.submittedText == unresolved.submittedText)
    #expect(restored.receiptRefusal == unresolved.receiptRefusal)
    #expect(restored.files.first?.data == Data([1, 2, 3]))
    #expect(reopened.deliveredOrder == model.deliveredOrder)
  }

  @Test func rapidTextEditsStayDurableAndRecoverIfDraftDirectoryIsRemoved() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let disk = storage(root)
    let (model, _) = SessionDetailModelTests().make(permission: nil, draftStore: disk)
    let photo = Data([0x89, 0x50, 0x4E, 0x47])
    model.attach(name: "shot.png", data: photo)

    var text = ""
    for index in 1 ... 120 {
      text += "word\(index) "
      model.draft = text
    }
    let (afterTyping, _) = SessionDetailModelTests().make(permission: nil, draftStore: storage(root))
    #expect(afterTyping.draft == text)
    #expect(afterTyping.attachments.first?.data == photo)

    // Removing the directory externally must recreate both directory and attachment bytes on the next keystroke.
    try FileManager.default.removeItem(at: disk.directory)
    model.draft = text + "after"
    let (recovered, _) = SessionDetailModelTests().make(permission: nil, draftStore: storage(root))
    #expect(recovered.draft == text + "after")
    #expect(recovered.attachments.first?.data == photo)
  }

  @Test func typingEditsDebounceDiskWritesAndFlushOnCloseBackgroundAndDebounceSettle() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let disk = storage(root)
    let (model, _) = SessionDetailModelTests().make(permission: nil, draftStore: disk)
    model.draftSaveDebounce = .milliseconds(80)

    // Rapid typing coalesces off the synchronous keystroke hot path.
    model.editDraft("H")
    model.editDraft("He")
    model.editDraft("Hello")
    #expect(model.pendingDraftSave != nil)
    #expect(try disk.load() == nil)

    // Closing the composer flushes immediately and durably.
    model.closeComposer()
    #expect(model.pendingDraftSave == nil)
    #expect(try disk.load()?.text == "Hello")

    // Leaving the app (`scenePhase != .active`) flushes immediately.
    model.editDraft("Hello world")
    #expect(model.pendingDraftSave != nil)
    #expect(try disk.load()?.text == "Hello")
    model.appIsActive = false
    #expect(model.pendingDraftSave == nil)
    #expect(try disk.load()?.text == "Hello world")

    // Idle pause past the debounce window writes automatically.
    model.appIsActive = true
    model.editDraft("Hello world!")
    #expect(model.pendingDraftSave != nil)
    let deadline = ContinuousClock.now + .seconds(2)
    while model.pendingDraftSave != nil, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(model.pendingDraftSave == nil)
    #expect(try disk.load()?.text == "Hello world!")

    // Sending cancels any pending debounced write and delivers cleanly.
    model.editDraft("Ship it")
    #expect(model.pendingDraftSave != nil)
    await model.send()
    #expect(model.pendingDraftSave == nil)
    #expect(model.draft.isEmpty)
  }
}
