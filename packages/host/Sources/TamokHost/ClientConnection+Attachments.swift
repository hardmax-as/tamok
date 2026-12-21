import Foundation
import TamokProtocol

// MARK: - Attachments and file previews (TAM-25)

extension ClientConnection {
  func handleAttachments(_ frame: ClientFrame) async {
    switch frame {
    case let .uploadAttachment(requestId, sessionId, chunk):
      await upload(requestId: requestId, sessionId: sessionId, chunk: chunk)
    case let .readFile(requestId, sessionId, request):
      await readFile(requestId: requestId, sessionId: sessionId, request: request)
    case let .saveRepositoryAttachment(requestId, sessionId, storedName, path, target, operationId):
      guard target.folder.count <= WireLimits.maxPathCharacters, target.identity.utf8.count <= 160,
            (target.attachmentsDirectory?.utf8.count ?? 0) <= 64, path.count <= WireLimits.maxPathCharacters
      else {
        outbox.yield(.writeResult(
          requestId: String(requestId.prefix(128)),
          error: AttachmentService.refusal("Invalid attachment destination.")
        ))
        return
      }
      await storeInRepository(
        requestId: requestId, sessionId: sessionId, storedName: storedName,
        save: RepositorySaves.Key(
          deviceId: deviceId, sessionId: sessionId, operationId: String(operationId.prefix(64)),
          target: target,
          path: String(path.prefix(WireLimits.maxPathCharacters))
        )
      )
    default:
      break
    }
  }

  /// One chunk of an upload, answered with one `writeResult` (after `attachmentStored` for the last chunk).
  /// Chunks do not go through the write gate (a 20 MB file is 160 of them); the store caps open uploads and
  /// sizes. Each finished or refused upload is audited once, with its name and size, never its contents.
  private func upload(requestId: String, sessionId: String, chunk: AttachmentChunk) async {
    let requestId = String(requestId.prefix(128))
    let sessionId = String(sessionId.prefix(256))
    let result: WireError?
    var stored: AttachmentStore.StoredFile?
    do {
      guard await server.devices.contains(id: deviceId) else {
        throw WireError(code: .unauthorized, message: "This device was unpaired")
      }
      guard let session = await server.registry.session(sessionId) else { throw SourceError.unknownSession(sessionId) }
      guard !session.isStoredPiHistory else { throw SourceError.notSupported }
      stored = try await server.attachments.store.receive(chunk, sessionId: sessionId, deviceId: deviceId)
      result = nil
    } catch {
      result = Self.wireError(error)
    }
    if result != nil || chunk.isLast && stored?.isRepeat != true {
      try? await server.audit.append(AuditEntry(
        time: Date(),
        deviceId: deviceId,
        sessionId: sessionId,
        kind: .uploadAttachment,
        byteCount: stored?.byteCount ?? chunk.totalBytes,
        result: result?.code.rawValue ?? "ok",
        detail: Self.auditDetail(name: stored?.name ?? chunk.name, bytes: stored?.byteCount ?? chunk.totalBytes)
      ))
    }
    if let stored {
      outbox.yield(.attachmentStored(StoredAttachment(
        requestId: requestId, sessionId: sessionId, uploadId: String(chunk.uploadId.prefix(128)), name: stored.name,
        path: stored.path, byteCount: stored.byteCount, kind: stored.kind, contentType: stored.contentType
      )))
    }
    outbox.yield(.writeResult(requestId: requestId, error: result))
  }

  /// A read: no write gate, no audit. The policy decides; the answer carries the path as asked.
  private func readFile(requestId: String, sessionId: String, request: FileReadRequest) async {
    let requestId = String(requestId.prefix(128))
    do {
      guard let session = await server.registry.session(sessionId) else {
        throw SourceError.unknownSession(sessionId)
      }
      let registry = server.registry
      let chunk: FilePreviewReader.Chunk = if request.path.hasPrefix(TranscriptImages.prefix) {
        try await registry.transcriptImage(request, sessionID: session.id)
      } else {
        try await server.attachments.read(request, session: session) {
          await (try? registry.transcript(sessionID: session.id, limit: Self.transcriptLimit)) ?? []
        }
      }
      outbox.yield(.fileContent(FileContent(
        requestId: requestId, sessionId: session.id, path: String(request.path.prefix(WireLimits.maxPathCharacters)),
        name: chunk.name, kind: chunk.kind, contentType: chunk.contentType, totalBytes: chunk.totalBytes,
        offset: chunk.offset, data: chunk.data, isLast: chunk.isLast, isThumbnail: chunk.isThumbnail,
        truncated: chunk.truncated
      )))
      outbox.yield(.writeResult(requestId: requestId, error: nil))
    } catch {
      outbox.yield(.writeResult(requestId: requestId, error: Self.wireError(error)))
    }
  }

  /// "IMG_0042.jpg, 2481234 bytes": the file name (capped, control characters removed) and size.
  static func auditDetail(name: String, bytes: Int) -> String {
    var clean = String.UnicodeScalarView()
    clean.append(contentsOf: name.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }.prefix(120))
    return "\(String(clean)), \(bytes) bytes"
  }

  /// The composer's "Save in the repository": a write like any other, audited with the path. A repeat of a save this
  /// host already finished for the same operation is answered with that first result (a retry after a lost reply).
  private func storeInRepository(
    requestId: String, sessionId: String, storedName: String, save: RepositorySaves.Key
  ) async {
    let path = save.path
    await write(
      requestId: requestId,
      sessionId: sessionId,
      kind: .storeAttachmentInRepository,
      byteCount: 0,
      detail: path
    ) {
      guard let session = await self.server.registry.session(sessionId) else {
        throw SourceError.unknownSession(sessionId)
      }
      guard session.repositoryAttachmentTarget != nil else { throw SourceError.notSupported }
      let store = self.server.attachments.store
      let earlier = await store.finishedRepositorySave(save)
      let stored = try await self.server.attachments.copyIntoRepository(
        storedName: storedName, relativePath: path, target: save.target, session: session, earlier: earlier
      )
      await store.recordRepositorySave(stored, for: save)
      self.outbox.yield(.attachmentStored(StoredAttachment(
        requestId: String(requestId.prefix(128)), sessionId: sessionId, uploadId: storedName, name: stored.name,
        path: stored.path, byteCount: stored.byteCount, kind: stored.kind, contentType: stored.contentType
      )))
    }
  }
}
