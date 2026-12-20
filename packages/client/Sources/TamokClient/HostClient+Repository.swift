import Foundation
import TamokProtocol

/// The composer sends the target it displayed and repeats the same operation ID if the save reply was lost.
public extension HostClient {
  func storeAttachmentInRepository(
    storedName _: String, path _: String, target _: RepositoryAttachmentTarget, operationId _: String,
    sessionId _: String
  ) async throws(ConnectionError) -> StoredAttachment {
    throw .server(WireError(code: .notSupported, message: "This host cannot save attachments in the repository."))
  }
}

public extension ConnectionHostClient {
  func storeAttachmentInRepository(
    storedName: String, path: String, target: RepositoryAttachmentTarget, operationId: String, sessionId: String
  ) async throws(ConnectionError) -> StoredAttachment {
    try await connection.storeAttachmentInRepository(
      storedName: storedName, path: path, target: target, operationId: operationId, sessionId: sessionId
    )
  }
}

public extension HostConnection {
  func storeAttachmentInRepository(
    storedName: String, path: String, target: RepositoryAttachmentTarget, operationId: String, sessionId: String
  ) async throws(ConnectionError) -> StoredAttachment {
    let id = Self.requestId()
    let frame = ClientFrame.saveRepositoryAttachment(
      requestId: id, sessionId: sessionId, storedName: storedName, path: path, target: target,
      operationId: operationId
    )
    try await write(frame, id: id, pending: nil)
    guard case let .attachmentStored(stored)? = await store.takeFileReply(id), stored.sessionId == sessionId else {
      throw .server(WireError(code: .adapterFailed, message: "The host did not say where it saved the file."))
    }
    return stored
  }
}
