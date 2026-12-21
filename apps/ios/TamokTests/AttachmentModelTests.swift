import Foundation
import ImageIO
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing
import UIKit
import UniformTypeIdentifiers

/// The composer's attachments (TAM-25): nothing uploads before Send; Send uploads every file, then sends the text
/// with their paths in one write; a failed upload sends nothing and keeps the files; limits are checked first.
@Suite(.timeLimit(.minutes(5)))
struct AttachmentModelTests {
  func make() -> (SessionDetailModel, FakeHostClient) {
    SessionDetailModelTests().make(permission: nil)
  }

  @Test func sendUploadsEachFileThenSendsTheTextWithTheirPaths() async {
    let (model, client) = make()
    model.attach(name: "a.png", data: Data([1, 2, 3]))
    model.attach(name: "notes.md", data: Data("hi".utf8))
    #expect(client.calls.isEmpty, "picking a file uploads nothing")
    model.draft = "Look at these"
    await model.send()
    #expect(client.calls == [
      .upload("a.png", 3, "s1"),
      .upload("notes.md", 2, "s1"),
      .text("Look at these\n/host/attachments/a.png\n/host/attachments/notes.md", "s1"),
    ])
    #expect(model.attachments.isEmpty)
    #expect(model.draft.isEmpty)
    #expect(model.uploadStatus == nil)
  }

  @Test func aPhotoAloneCanBeSent() async {
    let (model, client) = make()
    #expect(!model.canSend)
    model.attach(name: "a.jpg", data: Data([1]))
    #expect(model.canSend)
    await model.send()
    #expect(client.calls.last == .text("/host/attachments/a.jpg", "s1"))
  }

  @Test func aFailedUploadSendsNothingAndKeepsTheFiles() async {
    let (model, client) = make()
    model.attach(name: "a.jpg", data: Data([1]))
    model.draft = "hi"
    client.nextError = .timeout
    await model.send()
    #expect(client.calls == [.upload("a.jpg", 1, "s1")])
    #expect(model.outbox.first?.files.count == 1 && model.outbox.first?.draft == "hi")
    #expect(model.undecidedMessage?
      .receiptRefusal == "The connection was lost during the upload. Retry continues where it stopped.")
    #expect(model.attachments.isEmpty && model.draft.isEmpty && model.errorMessage == nil)
  }

  @Test func tooLargeAndTooManyFilesAreRefusedWhenPicked() {
    let (model, _) = make()
    model.attach(name: "big.mov", data: Data(count: WireLimits.maxAttachmentBytes + 1))
    #expect(model.attachments.isEmpty)
    #expect(model.errorMessage == AttachmentRules.tooLargeMessage)
    for index in 0 ..< WireLimits.maxAttachmentsPerMessage + 1 {
      model.attach(name: "\(index).png", data: Data([1]))
    }
    #expect(model.attachments.count == WireLimits.maxAttachmentsPerMessage)
    model.removeAttachment(model.attachments[0].id)
    #expect(model.attachments.count == WireLimits.maxAttachmentsPerMessage - 1)
  }

  @Test func theStopButtonStepsAsideWhileFilesWait() {
    let (model, _) = make()
    model.store.apply(.sessionUpdated(seq: 2, session: SessionSummary(
      id: "s1", title: "Session", agent: "claude", source: "zmx", cwd: nil, state: .working, statusSource: .hook,
      updatedAt: Date(), capabilities: [.sendText, .sendKeys]
    )))
    #expect(model.canInterrupt)
    model.attach(name: "a.png", data: Data([1]))
    #expect(!model.canInterrupt, "■ would send the text without the files")
  }

  @Test func markdownPreviewDropsLinksAndBoldsHeadings() {
    let attributed = MarkdownPreview.attributed("# Title\nSee [docs](https://example.com) and ![x](a.png).")
    #expect(attributed.runs.allSatisfy { $0.link == nil && $0.imageURL == nil })
    #expect(String(attributed.characters).hasPrefix("Title\nSee docs"))
  }

  @Test func attachPhotoDownscalesOversizedImageTo2048LongestSide() throws {
    let (model, _) = make()
    let large = Self.makeImage(width: 4032, height: 3024)
    let rawJPEG = try #require(large.jpegData(compressionQuality: 0.85))

    model.attachPhoto(large, name: "IMG_4032.jpg")
    let attachment = try #require(model.attachments.first)
    #expect(attachment.isImage)
    let decoded = try #require(UIImage(data: attachment.data))
    #expect(Int((decoded.size.width * decoded.scale).rounded()) == 2048)
    #expect(Int((decoded.size.height * decoded.scale).rounded()) == 1536)
    #expect(attachment.data.count < rawJPEG.count)
  }

  @Test func smallPhotosAndChosenFilesPreserveDimensionsAndBytes() throws {
    let (model, _) = make()
    let small = Self.makeImage(width: 640, height: 480)
    model.attachPhoto(small, name: "small.jpg")
    let photo = try #require(model.attachments.first)
    let decoded = try #require(UIImage(data: photo.data))
    #expect(Int((decoded.size.width * decoded.scale).rounded()) == 640)
    #expect(Int((decoded.size.height * decoded.scale).rounded()) == 480)

    let pdfBytes = Data("%PDF-1.7\nhello".utf8)
    let pdf = SessionDetailModel.prepared(name: "spec.pdf", data: pdfBytes)
    #expect(pdf.data == pdfBytes && !pdf.isImage)

    let rawBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x01, 0x02, 0xFF, 0xD9])
    let chosenJPEG = SessionDetailModel.prepared(name: "original.jpg", data: rawBytes)
    #expect(chosenJPEG.data == rawBytes && chosenJPEG.isImage)
  }

  @Test func downscaledPhotoJPEGAppliesEXIFOrientationAndPreservesSmallImages() async throws {
    let landscape = Self.makeImage(width: 3000, height: 2000)
    let cgImage = try #require(landscape.cgImage)
    let rotatedData = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(
      rotatedData as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil
    ))
    // EXIF orientation 6 (Right / 90 deg CW): raw 3000x2000 becomes portrait 2000x3000 -> 1365x2048.
    let props: [CFString: Any] = [
      kCGImagePropertyOrientation: 6,
      kCGImageDestinationLossyCompressionQuality: 0.85,
    ]
    CGImageDestinationAddImage(destination, cgImage, props as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))

    let downscaled = try #require(await SessionDetailModel.downscaledPhotoJPEG(from: rotatedData as Data))
    let decoded = try #require(UIImage(data: downscaled))
    let width = Int((decoded.size.width * decoded.scale).rounded())
    let height = Int((decoded.size.height * decoded.scale).rounded())
    #expect(height == 2048)
    #expect(abs(width - 1365) <= 1)

    let smallJPEG = try #require(Self.makeImage(width: 640, height: 480).jpegData(compressionQuality: 0.9))
    let smallOut = try #require(await SessionDetailModel.downscaledPhotoJPEG(from: smallJPEG))
    let smallDecoded = try #require(UIImage(data: smallOut))
    #expect(Int((smallDecoded.size.width * smallDecoded.scale).rounded()) == 640)
    #expect(Int((smallDecoded.size.height * smallDecoded.scale).rounded()) == 480)
  }

  @Test func multiChunkUploadReportsLiveProgressPercentInUploadStatus() async throws {
    let store = HostStore()
    let transport = MultiChunkUploadTransport()
    let connection = HostConnection(store: store, deviceId: "dev") { transport }
    let model = SessionDetailModel(sessionId: "s1", store: store, client: ConnectionHostClient(connection: connection))
    var seenStatuses: [String] = []
    await transport.setOnUploadChunk {
      let current = await MainActor.run { model.uploadStatus }
      if let current {
        await MainActor.run { seenStatuses.append(current) }
      }
    }

    await connection.start()
    try #require(await connection.waitUntilLive(timeout: .seconds(2)))
    defer { Task { await connection.stop() } }

    let twoChunks = Data(repeating: 0x41, count: WireLimits.attachmentChunkBytes * 2)
    model.attach(name: "first.jpg", data: twoChunks)
    model.attach(name: "second.jpg", data: twoChunks)
    await model.send()

    #expect(seenStatuses == [
      "Uploading 1 of 2…",
      "Uploading 1 of 2 (50%)…",
      "Uploading 2 of 2…",
      "Uploading 2 of 2 (50%)…",
    ])
    #expect(model.uploadStatus == nil)
  }

  private static func makeImage(width: Int, height: Int) -> UIImage {
    let format = UIGraphicsImageRendererFormat.default()
    format.scale = 1
    format.opaque = true
    let size = CGSize(width: width, height: height)
    return UIGraphicsImageRenderer(size: size, format: format).image { context in
      UIColor.systemBlue.setFill()
      context.fill(CGRect(origin: .zero, size: size))
      UIColor.systemOrange.setFill()
      for step in stride(from: 0, to: width, by: 64) {
        context.fill(CGRect(x: step, y: (step / 2) % height, width: 32, height: 48))
      }
    }
  }
}

private actor MultiChunkUploadTransport: HostTransport {
  private let queue = FrameQueue<Result<ServerFrame, ConnectionError>>()
  private var onUploadChunk: (@Sendable () async -> Void)?

  func setOnUploadChunk(_ handler: @escaping @Sendable () async -> Void) {
    onUploadChunk = handler
  }

  func connect() async throws(ConnectionError) {}

  func send(_ frame: ClientFrame) async throws(ConnectionError) {
    switch frame {
    case .hello:
      let session = SessionSummary(
        id: "s1", title: "Session", agent: "claude", source: "zmx", cwd: nil, state: .idle, statusSource: .hook,
        updatedAt: Date(), capabilities: [.sendText]
      )
      await queue.push(.success(.snapshot(seq: 1, sessions: [session])))
    case let .ping(nonce):
      await queue.push(.success(.pong(nonce: nonce)))
    case let .uploadAttachment(requestId, sessionId, chunk):
      await onUploadChunk?()
      if chunk.isLast {
        let stored = StoredAttachment(
          requestId: requestId, sessionId: sessionId, uploadId: chunk.uploadId, name: chunk.name,
          path: "/host/attachments/\(chunk.name)", byteCount: chunk.totalBytes, kind: .image,
          contentType: "image/jpeg"
        )
        await queue.push(.success(.attachmentStored(stored)))
      }
      await queue.push(.success(.writeResult(requestId: requestId, error: nil)))
    case let .sendText(requestId, _, _, _):
      await queue.push(.success(.writeResult(requestId: requestId, error: nil)))
    default:
      break
    }
  }

  func receive() async throws(ConnectionError) -> ServerFrame {
    guard let next = await queue.next() else { throw .closed }
    return try next.get()
  }

  func close() async {
    await queue.close()
  }
}
