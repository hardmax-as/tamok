import Foundation
import TamokProtocol

extension ClientConnection {
  struct ApprovalRead {
    let id: String
    let session: String
    let digest: String
    let next: Int
    let total: Int
  }

  func answer(sessionId: String, permissionId suppliedID: String, decision: PermissionDecision) async throws {
    let resolved = try await resolveApprovalContext(suppliedID, sessionId: sessionId, decision: decision)
    switch await server.registry.permissionOwner(sessionID: sessionId, permissionID: resolved.id) {
    case .unknownSession:
      throw SourceError.unknownSession(sessionId)
    case .stale:
      throw SourceError.stalePrompt
    case .broker:
      try await verifyQuestionCard(sessionId, resolved.id, decision, digest: resolved.digest)
      try await resolveBroker(permissionId: resolved.id, decision: decision, digest: resolved.digest)
    case let .source(source, rawID):
      guard !suppliedID.hasPrefix("push/"), let pending = await server.registry.session(sessionId)?.pendingPermission,
            pending.id == resolved.id
      else {
        throw SourceError.stalePrompt
      }
      guard pending.permits(decision, reviewedDigest: resolved.digest, reviewedLiveTerminal: resolved.liveTerminal)
      else {
        throw WireError(code: .refused, message: "Open the live terminal to inspect the complete request.")
      }
      try await source.answer(
        permissionID: resolved.id,
        decision: decision,
        sessionID: rawID,
        reviewedLiveTerminal: resolved.liveTerminal
      )
      await server.registry.refreshAfterWrite(sourceID: source.id)
    }
  }

  private struct ApprovalContext {
    let id: String
    let digest: String?
    let liveTerminal: Bool
  }

  private func resolveApprovalContext(
    _ suppliedID: String,
    sessionId: String,
    decision: PermissionDecision
  ) async throws -> ApprovalContext {
    let baseID = try await resolveNotificationID(suppliedID, sessionID: sessionId, decision: decision)
    if let read = approvalRead, read.session == sessionId, read.next == read.total,
       suppliedID == read.id + "/" + read.digest
    {
      return ApprovalContext(id: read.id, digest: read.digest, liveTerminal: false)
    }
    if !suppliedID.hasPrefix("push/"), suppliedID.hasSuffix(PermissionRequest.liveTerminalReviewSuffix) {
      guard screenSubscriptions.contains(sessionId) else {
        throw WireError(code: .refused, message: "Open the live terminal to inspect the complete request.")
      }
      let stripped = String(suppliedID.dropLast(PermissionRequest.liveTerminalReviewSuffix.count))
      return ApprovalContext(id: stripped, digest: nil, liveTerminal: true)
    }
    return ApprovalContext(id: baseID, digest: nil, liveTerminal: false)
  }

  private func resolveBroker(permissionId: String, decision: PermissionDecision, digest: String?) async throws {
    do {
      try await server.broker.resolve(permissionID: permissionId, decision: decision, reviewedDigest: digest)
    } catch BrokerError.unknownPermission {
      throw SourceError.stalePrompt
    } catch HookAnswerError.needsAnswer {
      throw WireError(code: .notSupported, message: "This question needs an answer, not Allow")
    } catch HookAnswerError.notAQuestion {
      throw WireError(code: .notSupported, message: "This prompt takes Allow or Deny")
    }
  }

  private func verifyQuestionCard(
    _ sessionId: String, _ permissionId: String, _ decision: PermissionDecision, digest: String?
  ) async throws {
    guard let card = await server.registry.session(sessionId)?.pendingPermission, card.id == permissionId else {
      throw SourceError.stalePrompt
    }
    if card.carriesQuestion, card.requiresMacReview, !card.permits(decision, reviewedDigest: digest) {
      throw WireError(code: .refused, message: "Review the complete question before answering.")
    }
  }

  private func resolveNotificationID(
    _ supplied: String,
    sessionID: String,
    decision: PermissionDecision
  ) async throws -> String {
    guard supplied.hasPrefix("push/") else { return supplied }
    guard let row = await server.registry.session(sessionID), let bound = PushActionBinding(row),
          supplied == bound.answerID, case let .permission(id, _, kind) = bound.subject,
          kind != .reviewOnly else { throw SourceError.stalePrompt }
    switch (kind, decision) {
    case (.tool, .deny), (.question, .deny), (.reviewQuestion, .deny), (.question, .answer): return id
    default: throw WireError(code: .refused, message: "Open the complete request in Tamok.")
    }
  }

  private func approvalPage(
    session: String,
    permission: String,
    digest: String,
    offset: Int
  ) async throws -> (Data, Int) {
    switch await server.registry.permissionOwner(sessionID: session, permissionID: permission) {
    case .broker: return try await server.broker.page(permissionID: permission, digest: digest, offset: offset)
    case let .source(source, rawID):
      let bytes = try await source.approvalEvidence(permissionID: permission, sessionID: rawID)
      guard bytes.indices.contains(offset),
            ApprovalEvidence.hash(bytes) == digest else { throw SourceError.stalePrompt }
      return (bytes.subdata(in: offset ..< min(offset + ApprovalEvidence.pageBytes, bytes.count)), bytes.count)
    default: throw SourceError.stalePrompt
    }
  }

  func readApprovalPage(id: String, session: String, permission: String, digest: String, offset: Int) async {
    do {
      try await requirePairedDevice()
      guard id.utf8.count <= 128, digest.utf8.count == 64, permission.utf8.count <= 160,
            let request = await server.registry.session(session)?.pendingPermission,
            request.id == permission, request.pages?.digest == digest
      else { throw SourceError.stalePrompt }
      if offset != 0 {
        guard let read = approvalRead, read.id == permission, read.session == session,
              read.digest == digest, read.next == offset else { throw SourceError.stalePrompt }
      }
      let (bytes, total) = try await approvalPage(
        session: session,
        permission: permission,
        digest: digest,
        offset: offset
      )
      approvalRead = ApprovalRead(
        id: permission,
        session: session,
        digest: digest,
        next: offset + bytes.count,
        total: total
      )
      outbox.yield(.approvalPage(requestId: id, bytes: bytes))
      outbox.yield(.writeResult(requestId: id, error: nil))
    } catch {
      outbox.yield(.writeResult(requestId: String(id.prefix(128)), error: Self.wireError(error)))
    }
  }
}
