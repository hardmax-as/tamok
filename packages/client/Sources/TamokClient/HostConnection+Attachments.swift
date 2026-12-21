import Foundation
import TamokProtocol

// MARK: - Attachments and file previews (TAM-25)

/// A whole file (or thumbnail) read from the host, assembled from its chunks. Untrusted bytes: images go through
/// the system decoder, text is shown verbatim.
public nonisolated struct FilePayload: Equatable, Sendable {
  public var path: String
  public var name: String
  public var kind: FileKind
  public var contentType: String
  public var data: Data
  public var isThumbnail: Bool
  public var truncated: Bool

  public init(
    path: String,
    name: String,
    kind: FileKind,
    contentType: String,
    data: Data,
    isThumbnail: Bool = false,
    truncated: Bool = false
  ) {
    self.path = path
    self.name = name
    self.kind = kind
    self.contentType = contentType
    self.data = data
    self.isThumbnail = isThumbnail
    self.truncated = truncated
  }
}

extension HostStore {
  func keepFileReply(_ frame: ServerFrame) {
    switch frame {
    case let .attachmentStored(value): fileReplies[String(value.requestId.prefix(128))] = frame
    case let .fileContent(value): fileReplies[String(value.requestId.prefix(128))] = frame
    default: break
    }
    // Replies nobody waits for (a request that timed out) are dropped rather than kept forever.
    if fileReplies.count > 16 {
      fileReplies.removeAll()
    }
  }

  func takeFileReply(_ requestId: String) -> ServerFrame? {
    fileReplies.removeValue(forKey: requestId)
  }
}

public extension HostConnection {
  nonisolated static let maxAttachmentUploadAttempts = 3
  nonisolated static let attachmentChunkExtraTimeout: Duration = .seconds(20)
  nonisolated static let attachmentReconnectWait: Duration = .seconds(30)

  /// Uploads one attached file in chunks, each after the previous one's `writeResult`, and returns where the host
  /// stored it. Only from the composer's Send tap. `progress` gets the fraction sent after each chunk.
  ///
  /// A dropped connection continues after the last confirmed chunk, which writes no session input. So does a later
  /// call with the same `uploadId`, the caller's ID for the file. A host that no longer has the first part gets it
  /// again.
  func uploadAttachment(
    name: String,
    data: Data,
    sessionId: String,
    uploadId: String? = nil,
    progress: (@Sendable (Double) async -> Void)? = nil
  ) async throws(ConnectionError) -> StoredAttachment {
    guard !data.isEmpty, data.count <= WireLimits.maxAttachmentBytes else {
      throw .server(WireError(code: .tooLarge, message: AttachmentRules.tooLargeMessage))
    }
    let file = UploadFile(
      key: uploadId ?? Self.requestId(), name: String(name.prefix(WireLimits.maxAttachmentNameCharacters)),
      data: data, sessionId: sessionId
    )
    // Nobody can continue an upload without an ID of its own once this call ends.
    defer {
      if uploadId == nil {
        uploads[file.key] = nil
      }
    }
    var failures = 0
    while true {
      let attemptLiveID = liveID
      let earlier = uploads[file.key]
      let upload = earlier ?? UploadProgress(wireId: Self.requestId())
      uploads[file.key] = upload
      do {
        return try await sendChunks(of: file, from: upload, progress: progress)
      } catch {
        if earlier != nil, case let .server(wire) = error, wire.code == .refused {
          // The host no longer has the first part, or it is an older one that refuses a chunk it already has.
          // The next attempt has an ID of its own, so a refusal of that one is final.
          continue
        }
        // A slow link that still gets chunks through may drop any number of times.
        failures = (uploads[file.key]?.confirmed ?? 0) > upload.confirmed ? 1 : failures + 1
        guard Self.isTransientUploadError(error), failures < Self.maxAttachmentUploadAttempts, running,
              !Task.isCancelled
        else {
          throw error
        }
        if isLive, attemptLiveID != nil, liveID == attemptLiveID {
          await reconnectNow()
        }
        guard await waitUntilLive(timeout: Self.attachmentReconnectWait), running, !Task.isCancelled else {
          throw error
        }
      }
    }
  }

  /// An upload the host has not finished: its ID on the wire, and how many bytes the host confirmed.
  internal nonisolated struct UploadProgress {
    var wireId: String
    var confirmed = 0
  }

  private nonisolated struct UploadFile {
    let key: String
    let name: String
    let data: Data
    let sessionId: String
  }

  private func sendChunks(
    of file: UploadFile, from upload: UploadProgress, progress: (@Sendable (Double) async -> Void)?
  ) async throws(ConnectionError) -> StoredAttachment {
    let data = file.data
    var offset = upload.confirmed
    while true {
      guard !Task.isCancelled else { throw .notConnected }
      let end = min(offset + WireLimits.attachmentChunkBytes, data.count)
      let chunk = AttachmentChunk(
        uploadId: upload.wireId, name: file.name, totalBytes: data.count, offset: offset,
        data: data.subdata(in: offset ..< end), isLast: end == data.count
      )
      let id = Self.requestId()
      do {
        try await write(
          .uploadAttachment(requestId: id, sessionId: file.sessionId, chunk: chunk),
          id: id,
          pending: nil,
          extraTimeout: Self.attachmentChunkExtraTimeout
        )
      } catch {
        if case .server = error {
          // The host drops an upload it refuses.
          uploads[file.key] = nil
        }
        throw error
      }
      if chunk.isLast {
        uploads[file.key] = nil
        await progress?(1)
        guard case let .attachmentStored(stored)? = await store.takeFileReply(id),
              stored.sessionId == file.sessionId
        else {
          throw .server(WireError(code: .adapterFailed, message: "The host did not say where it stored the file."))
        }
        return stored
      }
      uploads[file.key]?.confirmed = end
      await progress?(Double(end) / Double(data.count))
      offset = end
    }
  }

  /// Whether the host still has a file it stored earlier, by reading its last byte. The host deletes attachments after
  /// a while; a file it no longer serves counts as gone.
  func hasAttachment(_ file: StoredAttachment) async throws(ConnectionError) -> Bool {
    let isText = file.kind == .text || file.kind == .markdown
    let served = isText ? min(file.byteCount, WireLimits.maxTextPreviewBytes) : file.byteCount
    guard served > 0 else { return false }
    let id = Self.requestId()
    let request = FileReadRequest(path: file.path, offset: served - 1)
    do {
      try await write(.readFile(requestId: id, sessionId: file.sessionId, request: request), id: id, pending: nil)
    } catch {
      if case .server = error {
        return false
      }
      throw error
    }
    guard case let .fileContent(content)? = await store.takeFileReply(id) else { return false }
    return content.totalBytes == served
  }

  private nonisolated static func isTransientUploadError(_ error: ConnectionError) -> Bool {
    switch error {
    case .closed, .notConnected, .transport, .timeout: true
    case .invalidHostURL, .unauthorized, .undecodableFrame, .frameTooLarge, .damagedTranscript, .updateRequired,
         .server: false
    }
  }

  /// Reads a file the transcript names, read-only: a thumbnail in one chunk, or the whole file chunk by chunk
  /// (at most `WireLimits.maxImagePreviewBytes`).
  func readFile(sessionId: String, path: String, thumbnailPixels: Int? = nil) async throws(ConnectionError)
    -> FilePayload
  {
    var data = Data()
    var first: FileContent?
    while true {
      let id = Self.requestId()
      let request = FileReadRequest(path: path, offset: data.count, thumbnailPixels: thumbnailPixels)
      try await write(.readFile(requestId: id, sessionId: sessionId, request: request), id: id, pending: nil)
      guard case let .fileContent(content)? = await store.takeFileReply(id), content.offset == data.count,
            content.totalBytes <= WireLimits.maxImagePreviewBytes,
            data.count + content.data.count <= content.totalBytes
      else {
        throw .server(WireError(code: .adapterFailed, message: "The host sent a broken file."))
      }
      first = first ?? content
      data.append(content.data)
      if content.isLast || content.data.isEmpty {
        let head = first ?? content
        return FilePayload(
          path: path, name: String(head.name.prefix(255)), kind: head.kind, contentType: head.contentType, data: data,
          isThumbnail: head.isThumbnail, truncated: head.truncated
        )
      }
    }
  }
}

/// The app's side of the attachment rules: what the composer refuses before uploading, and how the stored paths
/// join the message text.
public nonisolated enum AttachmentRules {
  public static let tooLargeMessage = "Attachments can be at most \(WireLimits.maxAttachmentBytes / 1_048_576) MB."

  /// The message the agent gets: the user's text as typed, then each stored path on its own line. A path with a
  /// space is put in double quotes, so the agent reads it as one path.
  public static func message(text: String, paths: [String]) -> String {
    let quoted = paths.map { $0.contains(where: \.isWhitespace) ? "\"\($0)\"" : $0 }
    let typed = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? [] : [text]
    return (typed + quoted).joined(separator: "\n")
  }
}
