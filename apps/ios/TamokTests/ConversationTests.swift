import Foundation
import PDFKit
@testable import Tamok
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct ConversationTests {
  @Test func pdfFormFieldsStayReadOnly() {
    let delegate = PDFPreview.Coordinator()
    let widget: AnyClass = delegate.class(forAnnotationType: PDFAnnotationSubtype.widget.rawValue)
    #expect(ObjectIdentifier(widget) == ObjectIdentifier(PDFPreview.ReadOnlyWidget.self))
    let field = PDFPreview.ReadOnlyWidget(bounds: .zero, forType: .widget, withProperties: nil)
    field.isReadOnly = false
    #expect(field.isReadOnly)
  }

  @Test func adjacentToolsCountInFirstSeenOrder() {
    let start = Date()
    let read = TranscriptEntry(id: "a", role: .tool, text: "one", toolName: "Read", timestamp: start)
    var edit = TranscriptEntry(id: "b", role: .tool, text: "two", toolName: "Edit", timestamp: start)
    edit.toolResult = ToolResult(failed: true, endedAt: start.addingTimeInterval(14))
    var other = read
    other.id = "c"
    let rows = ConversationRow.group([read, edit, other, .init(id: "d", role: .assistant, text: "Done"), read])
    #expect(rows.count == 3)
    #expect(rows.first?.summary == "3 tool calls · Read ×2, Edit · 14 s")
    #expect(rows.first?.failures == 1)
  }
}

extension ConversationTests {
  @Test(arguments: [true, false])
  func refusedSendKeepsTheTextInItsBubbleWithTheReason(revoked: Bool) async {
    let (model, client) = SessionDetailModelTests().make(permission: nil)
    model.draft = "first\nsecond"
    let reason = "The keeper did not grant control. Your text was not sent."
    client.nextError = .server(revoked
      ? WireError(code: .unauthorized, message: reason)
      : WireError(code: .refused, message: reason, noSessionInput: true))
    await model.send()
    #expect(model.draft.isEmpty && model.errorMessage == nil)
    #expect(model.outbox.first?.state == .failed && model.outbox.first?.draft == "first\nsecond")
    #expect(model.undecidedMessage?
      .receiptRefusal == (revoked ? "The host no longer accepts this device. Pair again." : reason))
    #expect(client.calls == [.text("first\nsecond", "s1")])
  }

  @Test func retryResendsItsOwnTextOnlyOnTap() async throws {
    let (model, client) = SessionDetailModelTests().make(permission: nil)
    model.draft = "Try again"
    client.nextError = .server(.init(code: .rateLimited, message: "Wait"))
    await model.send()
    let row = try #require(model.outbox.first)
    #expect(row.state == .failed)
    model.draft = "My next question"
    await model.retry(row.id)
    #expect(row.state == .delivered && model.outbox.count == 1)
    #expect(client.calls == [.text("Try again", "s1"), .text("Try again", "s1")])
    #expect(model.draft == "My next question")
  }

  @Test(arguments: [false, true])
  func lostReceiptWaitsForTranscriptWithoutRepeatingTextOrInterrupt(_ interrupt: Bool) async throws {
    let harness = SessionViewModelTests().make()
    let model = harness.model
    let client = harness.client
    model.draft = "Do it once"
    client.nextError = .timeout
    if interrupt {
      await model.stop()
    } else {
      await model.send()
    }
    let item = try #require(model.outbox.first)
    #expect(item.state == .unconfirmed)
    #expect(model.draft.isEmpty && model.attachments.isEmpty)
    await model.lookUpReceipt(item)
    #expect(client.calls == [
      interrupt ? .interrupt("Do it once", "s1") : .text("Do it once", "s1"), .receipt(item.requestId),
    ])
    let echo = TranscriptEntry(id: "echo", role: .user, text: "Do it once", timestamp: .now)
    model.store.apply(.transcript(sessionId: "s1", entries: [echo], replace: false))
    model.reconcile()
    #expect(model.outbox.isEmpty && model.deliveredIDs == ["echo"])
    #expect(model.transcript.map(\.id) == ["echo"])
  }

  @Test func repeatedMessagesReconcileOneForOneAcrossClockSkewAndWhitespace() async {
    let (model, _) = SessionDetailModelTests().make(permission: nil)
    let old = TranscriptEntry(id: "old", role: .user, text: "fix this", timestamp: .now)
    model.store.apply(.transcript(sessionId: "s1", entries: [old], replace: true))
    for _ in 0 ..< 2 {
      model.draft = " fix\nthis  "
      await model.send()
    }
    #expect(model.transcript.count == 3)
    var echo = old
    echo.id = "first"
    echo.timestamp = Date().addingTimeInterval(-2)
    model.store.apply(.transcript(sessionId: "s1", entries: [echo], replace: false))
    #expect(model.transcript.count == 3)
    model.reconcile()
    #expect(model.outbox.count == 1)
    echo.id = "second"
    model.store.apply(.transcript(sessionId: "s1", entries: [echo], replace: false))
    model.reconcile()
    #expect(model.transcript.map(\.id) == ["old", "first", "second"])
    #expect(model.outbox.isEmpty)
    #expect(model.deliveredIDs == ["first", "second"])
  }

  @Test func aPhotoEchoedAsAnImagePlaceholderReconcilesOnce() {
    let path = "/Users/fixture/Library/Application Support/Tamok/attachments/s1/photo-1.jpg"
    let item = OutgoingMessage(draft: "Look at this", files: [], interrupt: false, existingIDs: [])
    item.paths = [path]
    item.submittedText = "Look at this\n\"\(path)\""
    #expect(item.matches(TranscriptEntry(id: "echo", role: .user, text: "[Image #47]Look at this", timestamp: .now)))
    let other = TranscriptEntry(id: "other", role: .user, text: "[Image #48]Something else", timestamp: .now)
    #expect(!item.matches(other))
    let photoOnly = OutgoingMessage(draft: "", files: [], interrupt: false, existingIDs: [])
    photoOnly.paths = [path]
    photoOnly.submittedText = "\"\(path)\""
    #expect(photoOnly.matches(TranscriptEntry(id: "solo", role: .user, text: "[Image #49]", timestamp: .now)))
  }

  @Test func twoPhotosSubmittedWhileWorkingReconcileAfterALostReceipt() async throws {
    let (model, client) = SessionDetailModelTests().make(permission: nil)
    var working = try #require(model.session)
    working.state = .working
    model.store.apply(.sessionUpdated(seq: 2, session: working))
    let photo = try #require(Data(base64Encoded:
      "iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFklEQVR4nGPomLmKJMQwqmFUw/DVAADiMssQBwCLowAAAABJRU5ErkJggg=="
    ))
    client.beforeTextReceipt = { _ in client.nextError = .timeout }
    model.attach(name: "first.png", data: photo)
    model.draft = "First caption"
    await model.send()
    #expect(model.outbox.first?.state == .unconfirmed)
    client.beforeTextReceipt = nil
    model.attach(name: "second.png", data: photo)
    model.draft = "Second caption"
    await model.send()
    for name in ["first.png", "second.png"] {
      guard case let .loaded(bytes) = model.previews.thumbnails["/host/attachments/" + name] else {
        Issue.record("The uploaded photo has no thumbnail")
        return
      }
      #expect(UIImage(data: bytes) != nil)
    }
    let calls = client.calls
    let rows = [
      TranscriptEntry(id: "echo:0", role: .user, text: "[Image #84]First caption", timestamp: .now),
      TranscriptEntry(id: "echo:0:photo-1", role: .user, text: "[Image #85]Second caption", timestamp: .now),
    ]
    model.store.apply(.transcript(sessionId: "s1", entries: rows, replace: true))
    model.reconcile()
    #expect(model.outbox.isEmpty && model.deliveredIDs == Set(rows.map(\.id)))
    #expect(model.transcript == rows && client.calls == calls)
  }

  @Test func aQueuedPhotoEchoOffersTheEmbeddedThumbnail() {
    var entry = TranscriptEntry(id: "echo", role: .user, text: "[Image #1]First", kind: .queued)
    let handle = "image:" + String(repeating: "a", count: 64)
    entry.userImageIDs = [handle, handle, "/unverified.jpg"]
    #expect(TranscriptRow(entry: entry).userReferences == [FileReference(path: handle, kind: .image)])
  }

  @Test func localPhotoIsAvailableUntilTheHostAcceptsTheWrite() async {
    let (model, client) = SessionDetailModelTests().make(permission: nil)
    let bytes = Data([1, 2, 3])
    model.attach(name: "photo.png", data: bytes)
    model.draft = "Please inspect"
    client.beforeTextReceipt = { text in
      let item = model.outbox.first
      #expect(item?.state == .sending)
      #expect(item?.localFiles.values.first?.data == bytes)
      model.store.apply(.transcript(sessionId: "s1", entries: [
        .init(id: "echo", role: .user, text: text, timestamp: .now),
      ], replace: false))
      #expect(model.transcript.count == 1)
    }
    await model.send()
    #expect(model.transcript.map(\.id) == ["echo"])
    #expect(model.outbox.isEmpty)
  }
}
