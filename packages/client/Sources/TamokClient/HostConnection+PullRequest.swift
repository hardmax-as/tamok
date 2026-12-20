import Foundation
import TamokProtocol

extension HostStore {
  func keepPullRequestReply(_ frame: ServerFrame) {
    guard case let .pullRequestDetails(id, _, _) = frame else { return }
    if pullRequestReplies.count >= 16 {
      pullRequestReplies.removeAll()
    }
    pullRequestReplies[String(id.prefix(128))] = frame
  }

  func takePullRequestReply(_ id: String) -> ServerFrame? {
    pullRequestReplies.removeValue(forKey: id)
  }
}

public extension HostConnection {
  /// Reads the host's already cached PR. Older hosts do not advertise this read and receive no new frame.
  func readPullRequest(sessionId: String) async throws(ConnectionError) -> PullRequestBadge? {
    let fallback = await store.sessions[sessionId]?.inboxRow?.pullRequest
    guard fallback?.detailsAvailable == true else { return fallback }
    let id = Self.requestId()
    do {
      try await write(.readPullRequest(requestId: id, sessionId: sessionId), id: id, pending: nil)
    } catch {
      if case let .server(failure) = error, failure.code == .notSupported {
        return fallback
      }
      throw error
    }
    guard case let .pullRequestDetails(_, returnedSession, badge)? = await store.takePullRequestReply(id),
          returnedSession == sessionId
    else {
      throw .server(WireError(code: .adapterFailed, message: "The host did not return this pull request."))
    }
    return badge.map(PullRequestDetails.sanitized)
  }
}
