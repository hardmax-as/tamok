import Foundation
import TamokClient
import TamokProtocol

/// Where the host keeps an attachment it received. It travels with the attachment, on screen and on disk, so a retry
/// or a new message with the same file does not upload it again.
nonisolated struct StoredUpload: Codable, Equatable {
  var file: StoredAttachment
  /// The copy in the session's folder, when the user chose one.
  var inRepository: StoredAttachment?
}

/// How far the files of one message have come.
nonisolated struct UploadProgress: Equatable {
  var status: String
  /// Of all the message's bytes.
  var fraction: Double
}

extension SessionDetailModel {
  /// "Uploading 1 of 2…" while a message's files upload.
  var uploadStatus: String? {
    outbox.first { $0.state == .sending }?.upload?.status
  }

  /// Uploads what the host does not have yet, one file at a time.
  func uploadFiles(
    of item: OutgoingMessage, background: any BackgroundTimeTask, client: any HostClient
  ) async throws(ConnectionError) {
    item.paths.removeAll()
    let bytes = item.files.map(\.data.count)
    let total = Double(max(bytes.reduce(0, +), 1))
    for index in item.files.indices {
      try item.continueUnlessExpired()
      let before = Double(bytes[..<index].reduce(0, +))
      let position = "\(index + 1) of \(bytes.count)"
      let show: @MainActor @Sendable (String, Double) -> Void = { [weak item] status, fraction in
        let done = (before + fraction * Double(bytes[index])) / total
        item?.upload = UploadProgress(status: status, fraction: done)
        background.report(done, status: "Uploading \(position)…")
      }
      let sent = try await upload(index, of: item, position: position, show: show, client: client)
      item.paths.append(sent.path)
      item.sizes[sent.path] = sent.byteCount
      show("Uploading \(position)…", 1)
      saveComposerDraft()
    }
  }

  private func upload(
    _ index: Int, of item: OutgoingMessage, position: String,
    show: @escaping @MainActor @Sendable (String, Double) -> Void,
    client: any HostClient
  ) async throws(ConnectionError) -> StoredAttachment {
    let file = item.files[index]
    show("Uploading \(position)…", 0)
    if let saved = file.stored?.inRepository, try await has(saved, for: item, client: client) {
      return saved
    }
    if let stored = file.stored, try await !has(stored.file, for: item, client: client) {
      // The host deletes attachments after a while.
      item.files[index].stored?.file = try await send(file, position: position, of: item, show: show, client: client)
    } else if file.stored == nil {
      let stored = try await send(file, position: position, of: item, show: show, client: client)
      item.files[index].stored = StoredUpload(file: stored)
    }
    saveComposerDraft()
    guard let stored = item.files[index].stored else { throw .notConnected }
    guard let path = file.repositoryPath, let target = file.repositoryTarget else { return stored.file }
    show("Saving \(path)…", 1)
    let saved: StoredAttachment
    do {
      saved = try await onceConnected(item, client: client) { () throws(ConnectionError) in
        try await client.storeAttachmentInRepository(
          storedName: stored.file.name, path: path, target: target, operationId: file.id.uuidString,
          sessionId: self.sessionId
        )
      }
    } catch {
      // The copy from an earlier attempt is there, and the agent has changed it since. The host never writes over it.
      if let earlier = stored.inRepository, case let .server(wire) = error, wire.code == .refused {
        return earlier
      }
      throw error
    }
    item.files[index].stored?.inRepository = saved
    if file.isImage, let thumbnail = file.thumbnail {
      previews.rememberUploadedThumbnail(thumbnail, path: saved.path)
    }
    return saved
  }

  private func send(
    _ file: PendingAttachment, position: String, of item: OutgoingMessage,
    show: @escaping @MainActor @Sendable (String, Double) -> Void, client: any HostClient
  ) async throws(ConnectionError) -> StoredAttachment {
    let sessionId = sessionId
    let work = Task { () -> Result<StoredAttachment, ConnectionError> in
      do throws(ConnectionError) {
        return try await .success(client.uploadAttachment(
          name: file.name, data: file.data, sessionId: sessionId, uploadId: file.id.uuidString.lowercased()
        ) { fraction in
          guard fraction > 0, fraction < 1 else { return }
          await show("Uploading \(position) (\(Int((fraction * 100).rounded()))%)…", fraction)
        })
      } catch {
        return .failure(error)
      }
    }
    item.uploading = work
    let result = await work.value
    item.uploading = nil
    let stored = try result.get()
    if file.isImage, let thumbnail = file.thumbnail {
      previews.rememberUploadedThumbnail(thumbnail, path: stored.path)
    }
    return stored
  }

  private func has(
    _ file: StoredAttachment, for item: OutgoingMessage, client: any HostClient
  ) async throws(ConnectionError) -> Bool {
    try await onceConnected(item, client: client) { () throws(ConnectionError) in
      try await client.hasAttachment(file)
    }
  }

  /// Runs a step that is safe to repeat, and once more after a connection that dropped under it is back.
  private func onceConnected<Value>(
    _ item: OutgoingMessage, client: any HostClient, step: () async throws(ConnectionError) -> Value
  ) async throws(ConnectionError) -> Value {
    do {
      return try await step()
    } catch {
      guard !error.isHostAnswer, !item.expired, await client.waitUntilLive(), !item.expired else { throw error }
      return try await step()
    }
  }
}
