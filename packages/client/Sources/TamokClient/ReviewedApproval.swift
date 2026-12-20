import Foundation
import TamokProtocol

public nonisolated struct ReviewedApproval: Sendable {
  public let request: PermissionRequest
  public let blocks: [String]
  public let permissionID: String

  public init?(request: PermissionRequest, bytes: Data) {
    guard let manifest = request.pages, bytes.count == manifest.byteCount,
          ApprovalEvidence.hash(bytes) == manifest.digest, let text = String(data: bytes, encoding: .utf8)
    else { return nil }
    self.request = request
    var remaining = text[...]
    var blocks: [String] = []
    while !remaining.isEmpty {
      let prefix = remaining.prefix(2048)
      let end = prefix.lastIndex(of: "\n").map { remaining.index(after: $0) } ?? prefix.endIndex
      blocks.append(String(remaining[..<end]))
      remaining = remaining[end...]
    }
    self.blocks = blocks
    permissionID = manifest.reviewedID(request.id)
  }
}

public extension HostConnection {
  internal func keepApprovalReply(_ frame: ServerFrame) {
    guard case let .approvalPage(id, bytes) = frame, id == approvalRead.request,
          bytes.count <= ApprovalEvidence.pageBytes else { return }
    approvalRead.reply = bytes
  }

  func readApprovalEvidence(
    _ request: PermissionRequest,
    sessionId: String
  ) async throws(ConnectionError) -> ReviewedApproval {
    guard let manifest = request.pages, (1 ... ApprovalEvidence.maxBytes).contains(manifest.byteCount),
          manifest.digest.utf8.count == 64, approvalRead.request == nil else { throw .undecodableFrame }
    approvalRead.request = Self.requestId()
    let connection = liveID
    var bytes = Data()
    defer { approvalRead.request = nil; approvalRead.reply = nil }
    while bytes.count < manifest.byteCount {
      guard !Task.isCancelled, liveID == connection,
            await store.sessions[sessionId]?.pendingPermission == request
      else {
        throw .server(WireError(code: .stalePrompt, message: "The permission request changed."))
      }
      let id = Self.requestId()
      approvalRead.request = id
      approvalRead.reply = nil
      try await write(.readApprovalPage(
        requestId: id,
        sessionId: sessionId,
        permissionId: request.id,
        digest: manifest.digest,
        offset: bytes.count
      ), id: id, pending: nil)
      guard let page = approvalRead.reply, page.count == min(
        ApprovalEvidence.pageBytes,
        manifest.byteCount - bytes.count
      )
      else { throw .undecodableFrame }
      bytes.append(page)
    }
    guard let review = ReviewedApproval(request: request, bytes: bytes),
          await store.sessions[sessionId]?.pendingPermission == request else { throw .undecodableFrame }
    return review
  }
}

public extension HostClient {
  func readApprovalEvidence(
    _: PermissionRequest,
    sessionId _: String
  ) async throws(ConnectionError) -> ReviewedApproval {
    throw .server(WireError(code: .notSupported, message: "Approval evidence unavailable"))
  }
}

public extension ConnectionHostClient {
  func readApprovalEvidence(
    _ request: PermissionRequest,
    sessionId: String
  ) async throws(ConnectionError) -> ReviewedApproval {
    try await connection.readApprovalEvidence(request, sessionId: sessionId)
  }
}
