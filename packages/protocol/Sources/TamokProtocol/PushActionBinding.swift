import Foundation

/// Authenticated routing and the exact appearance or ordinary-message revision offered by the host.
public struct PushActionBinding: Codable, Equatable, Sendable {
  public enum Subject: Codable, Equatable, Sendable {
    case permission(id: String, digest: String, kind: Kind)
    case message(revision: UUID)
  }

  public enum Kind: String, Codable, Sendable {
    case tool, question, reviewQuestion, reviewOnly
  }

  public let session: String
  public let subject: Subject

  public init?(_ row: SessionSummary) {
    session = PushReference.forSession(row.id)
    if let request = row.pendingPermission {
      guard row.capabilities.contains(.answerPermission), request.id.utf8.count <= 160,
            let bytes = try? WireCoding.wireEncoder().encode(request) else { return nil }
      // Only the held callback has an invocation identity. Screen captures can repeat between polls.
      let kind: Kind = if !request.id.hasPrefix("hook-") || request.isScreenDialog {
        .reviewOnly
      } else if request.kind == .toolUse {
        .tool
      } else {
        request.evidenceComplete == true ? .question : .reviewQuestion
      }
      subject = .permission(id: request.id, digest: ApprovalEvidence.hash(bytes), kind: kind)
    } else if let revision = row.broadcastRevision, row.broadcastState != nil {
      subject = .message(revision: revision)
    } else {
      return nil
    }
  }

  /// A host that predates action bindings cannot match this as a permission ID.
  public var answerID: String? {
    guard case let .permission(id, digest, _) = subject else { return nil }
    return "push/" + session + "/" + id + "/" + digest
  }
}
