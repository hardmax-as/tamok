import CoreGraphics
import Foundation
import ImageIO
import TamokProtocol
import UniformTypeIdentifiers

/// The demo host's attachments and file previews (TAM-25), with the real host's rules where they show: uploads
/// in order up to the size cap, images and text only, dotfiles refused. Uploads stay in memory on the phone.
extension DemoHost {
  func handleAttachments(_ frame: ClientFrame) async {
    switch frame {
    case let .uploadAttachment(requestId, sessionId, chunk):
      await receive(chunk, requestId: requestId, sessionId: sessionId)
    case let .readFile(requestId, sessionId, request):
      guard let file = DemoFiles.file(at: request.path, uploads: uploads) else {
        let error = WireError(code: .refused, message: "Tamok shows only files in this session's folder.")
        return await emit(.writeResult(requestId: requestId, error: error))
      }
      let thumbnail = request.thumbnailPixels != nil && file.kind == .image
      await emit(.fileContent(FileContent(
        requestId: requestId, sessionId: sessionId, path: request.path, name: file.name, kind: file.kind,
        contentType: thumbnail ? "image/png" : file.contentType, totalBytes: file.data.count, offset: 0,
        data: file.data, isLast: true, isThumbnail: thumbnail
      )))
      await emit(.writeResult(requestId: requestId, error: nil))
    case let .saveRepositoryAttachment(requestId, sessionId, storedName, path, target, operationId):
      guard sessions[sessionId]?.repositoryAttachmentTarget == target else {
        return await emit(.writeResult(
          requestId: requestId,
          error: WireError(code: .refused, message: "Choose the destination again.")
        ))
      }
      await storeInRepository(requestId: requestId, sessionId: sessionId, save: RepositorySave(
        storedName: storedName, path: path, folder: target.folder, operationId: operationId
      ))
    default:
      break
    }
  }

  /// One `storeAttachmentInRepository` request's own values.
  private struct RepositorySave {
    let storedName: String
    let path: String
    let folder: String
    let operationId: String
  }

  /// As the real host: only an upload of this session, only while it is in the folder the user saw, only inside that
  /// folder, never over an existing file, and a repeat of a finished operation answered with its first result.
  private func storeInRepository(requestId: String, sessionId: String, save: RepositorySave) async {
    let (storedName, path, folder, operationId) = (save.storedName, save.path, save.folder, save.operationId)
    if let cwd = sessions[sessionId]?.cwd, cwd != folder {
      let error = WireError(code: .refused, message: "This session is in another folder now.")
      return await emit(.writeResult(requestId: requestId, error: error))
    }
    guard let file = uploads[DemoFiles.attachmentsFolder + "/" + storedName], let cwd = sessions[sessionId]?.cwd,
          !path.hasPrefix("/"), !path.split(separator: "/").contains("..")
    else {
      let error = WireError(code: .refused, message: "Choose a file name inside the session's folder.")
      return await emit(.writeResult(requestId: requestId, error: error))
    }
    let destination = cwd + "/" + path
    let operation = sessionId + "\u{1F}" + operationId + "\u{1F}" + destination
    if !operationId.isEmpty, repositorySaves.contains(operation), let saved = uploads[destination] {
      await emit(.attachmentStored(StoredAttachment(
        requestId: requestId, sessionId: sessionId, uploadId: storedName, name: (path as NSString).lastPathComponent,
        path: destination, byteCount: saved.data.count, kind: saved.kind, contentType: saved.contentType
      )))
      return await emit(.writeResult(requestId: requestId, error: nil))
    }
    guard uploads[destination] == nil else {
      let error = WireError(code: .refused, message: "\(path) already exists. Choose another name.")
      return await emit(.writeResult(requestId: requestId, error: error))
    }
    uploads[destination] = file
    repositorySaves.insert(operation)
    await emit(.attachmentStored(StoredAttachment(
      requestId: requestId, sessionId: sessionId, uploadId: storedName, name: (path as NSString).lastPathComponent,
      path: destination, byteCount: file.data.count, kind: file.kind, contentType: file.contentType
    )))
    await emit(.writeResult(requestId: requestId, error: nil))
  }

  private func receive(_ chunk: AttachmentChunk, requestId: String, sessionId: String) async {
    guard sessions[sessionId] != nil else {
      let error = WireError(code: .unknownSession, message: "gone")
      return await emit(.writeResult(requestId: requestId, error: error))
    }
    guard chunk.totalBytes <= WireLimits.maxAttachmentBytes else {
      let error = WireError(code: .tooLarge, message: AttachmentRules.tooLargeMessage)
      return await emit(.writeResult(requestId: requestId, error: error))
    }
    var data = chunk.offset == 0 ? Data() : partialUploads[chunk.uploadId] ?? Data()
    guard data.count == chunk.offset else {
      partialUploads[chunk.uploadId] = nil
      let error = WireError(code: .refused, message: "Upload chunks arrived out of order")
      return await emit(.writeResult(requestId: requestId, error: error))
    }
    data.append(chunk.data)
    guard chunk.isLast else {
      partialUploads[chunk.uploadId] = data
      return await emit(.writeResult(requestId: requestId, error: nil))
    }
    partialUploads[chunk.uploadId] = nil
    let name = DemoFiles.storedName(chunk.name)
    let path = DemoFiles.attachmentsFolder + "/" + name
    let kind = DemoFiles.kind(of: data)
    uploads[path] = DemoFiles.File(name: name, kind: kind.0, contentType: kind.1, data: data)
    await emit(.attachmentStored(StoredAttachment(
      requestId: requestId, sessionId: sessionId, uploadId: chunk.uploadId, name: name, path: path,
      byteCount: data.count, kind: kind.0, contentType: kind.1
    )))
    await emit(.writeResult(requestId: requestId, error: nil))
  }
}

/// The demo's files: the release page image and release notes the "Write release notes" session names, and the
/// attachments uploaded in this run.
nonisolated enum DemoFiles {
  static let heroPath = "docs/release/hero.png"
  static let reportPath = "docs/release/proof.pdf"
  static let toolImage = "image:demo-release"
  static let notesPath = "docs/RELEASE-0.4.md"
  static let root = "/Users/demo/dev/docs"
  static let attachmentsFolder = "/Users/demo/Library/Application Support/Tamok/attachments/demo-notes"
  private static let hero = heroPNG()
  private static let proof = proofPDF()
  static let notes = """
  # Tamok 0.4

  - **Attachments:** send photos and files to your agents from the phone.
  - **Previews:** images the agent made show inline; tap a file to read it.
  - See [the changelog](https://example.com/changelog) for everything else.
  """

  struct File: Equatable, Sendable {
    var name: String
    var kind: FileKind
    var contentType: String
    var data: Data
  }

  static func file(at path: String, uploads: [String: File]) -> File? {
    if let upload = uploads[path] {
      return upload
    }
    let relative = path.hasPrefix(root + "/") ? String(path.dropFirst(root.count + 1)) : path
    guard !relative.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else { return nil }
    switch relative {
    case reportPath: return File(name: "proof.pdf", kind: .pdf, contentType: "application/pdf", data: proof)
    case toolImage, heroPath: return File(name: "hero.png", kind: .image, contentType: "image/png", data: hero)
    case notesPath:
      return File(name: "RELEASE-0.4.md", kind: .markdown, contentType: "text/markdown", data: Data(notes.utf8))
    default: return nil
    }
  }

  static func withSizes(_ entry: TranscriptEntry, uploads: [String: File]) -> TranscriptEntry {
    var entry = entry
    let paths = FileReferences.references(in: entry).map(\.path) + (entry.toolResult?.imageIDs ?? [])
    for path in paths {
      if let file = file(at: path, uploads: uploads) {
        if entry.fileSizes == nil {
          entry.fileSizes = [:]
        }
        entry.fileSizes?[path] = file.data.count
      }
    }
    return entry
  }

  static func proofPDF() -> Data {
    let data = NSMutableData()
    var rect = CGRect(x: 0, y: 0, width: 360, height: 480)
    guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &rect, nil)
    else { return Data() }
    context.beginPDFPage(nil)
    if let source = CGImageSourceCreateWithData(hero as CFData, nil),
       let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    {
      context.draw(image, in: CGRect(x: 20, y: 180, width: 320, height: 220))
    }
    context.endPDFPage()
    context.closePDF()
    return data as Data
  }

  static func storedName(_ name: String) -> String {
    let last = name.split(separator: "/").last.map(String.init) ?? "attachment"
    let clean = String(last.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" ? $0 : "-" }.prefix(70))
    return "20261128-101500-" + (clean.isEmpty ? "attachment" : clean)
  }

  static func kind(of data: Data) -> (FileKind, String) {
    let head = [UInt8](data.prefix(8))
    if head.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
      return (.image, "image/png")
    }
    if head.starts(with: [0xFF, 0xD8, 0xFF]) {
      return (.image, "image/jpeg")
    }
    if head.starts(with: Array("%PDF".utf8)) {
      return (.pdf, "application/pdf")
    }
    return (.text, "text/plain")
  }

  /// A 360×240 sketch of a release page: a dark header bar, a headline and three feature cards.
  static func heroPNG() -> Data {
    let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    guard let context = CGContext(
      data: nil, width: 360, height: 240, bitsPerComponent: 8, bytesPerRow: 0, space: space,
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ) else { return Data() }
    func fill(_ rect: CGRect, _ gray: CGFloat, blue: CGFloat = 0, radius: CGFloat = 6) {
      context.setFillColor(CGColor(red: gray, green: gray + blue * 0.4, blue: gray + blue, alpha: 1))
      context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
      context.fillPath()
    }
    fill(CGRect(x: 0, y: 0, width: 360, height: 240), 0.96, radius: 0)
    fill(CGRect(x: 0, y: 200, width: 360, height: 40), 0.14, blue: 0.12, radius: 0)
    fill(CGRect(x: 24, y: 160, width: 200, height: 18), 0.2)
    fill(CGRect(x: 24, y: 136, width: 140, height: 10), 0.6)
    for index in 0 ..< 3 {
      let x = 24 + CGFloat(index) * 108
      fill(CGRect(x: x, y: 28, width: 96, height: 84), 0.88, blue: 0.08, radius: 10)
      fill(CGRect(x: x + 12, y: 84, width: 28, height: 16), 0.2, blue: 0.45, radius: 4)
    }
    guard let image = context.makeImage() else { return Data() }
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
    else { return Data() }
    CGImageDestinationAddImage(destination, image, nil)
    return CGImageDestinationFinalize(destination) ? data as Data : Data()
  }
}
