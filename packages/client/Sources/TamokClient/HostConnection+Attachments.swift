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
  nonisolated static let attachmentReconnectWait: Duration = .seconds(8)

  /// Uploads one attached file in chunks, each after the previous one's `writeResult`, and returns where the host
  /// stored it. Only from the composer's Send tap. `progress` gets the fraction sent after each chunk.
  /// Retries transient socket drops cleanly with a fresh `uploadId` because staging a file writes no session input.
  func uploadAttachment(
    name: String,
    data: Data,
    sessionId: String,
    progress: (@Sendable (Double) async -> Void)? = nil
  ) async throws(ConnectionError) -> StoredAttachment {
    guard !data.isEmpty, data.count <= WireLimits.maxAttachmentBytes else {
      throw .server(WireError(code: .tooLarge, message: AttachmentRules.tooLargeMessage))
    }
    let cleanName = String(name.prefix(WireLimits.maxAttachmentNameCharacters))
    for attempt in 1 ... Self.maxAttachmentUploadAttempts {
      let attemptLiveID = liveID
      do {
        return try await uploadAttachmentOnce(name: cleanName, data: data, sessionId: sessionId, progress: progress)
      } catch {
        guard Self.isTransientUploadError(error),
              attempt < Self.maxAttachmentUploadAttempts,
              running,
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
    throw .notConnected
  }

  private func uploadAttachmentOnce(
    name: String,
    data: Data,
    sessionId: String,
    progress: (@Sendable (Double) async -> Void)?
  ) async throws(ConnectionError) -> StoredAttachment {
    let uploadId = Self.requestId()
    var offset = 0
    while true {
      let end = min(offset + WireLimits.attachmentChunkBytes, data.count)
      let chunk = AttachmentChunk(
        uploadId: uploadId, name: name, totalBytes: data.count, offset: offset,
        data: data.subdata(in: offset ..< end), isLast: end == data.count
      )
      let id = Self.requestId()
      try await write(
        .uploadAttachment(requestId: id, sessionId: sessionId, chunk: chunk),
        id: id,
        pending: nil,
        extraTimeout: Self.attachmentChunkExtraTimeout
      )
      await progress?(Double(end) / Double(data.count))
      if chunk.isLast {
        guard case let .attachmentStored(stored)? = await store.takeFileReply(id), stored.sessionId == sessionId else {
          throw .server(WireError(code: .adapterFailed, message: "The host did not say where it stored the file."))
        }
        return stored
      }
      offset = end
    }
  }

  private nonisolated static func isTransientUploadError(_ error: ConnectionError) -> Bool {
    switch error {
    case .closed, .notConnected, .transport, .timeout: true
    case .invalidHostURL, .unauthorized, .undecodableFrame, .frameTooLarge, .damagedTranscript, .server: false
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
