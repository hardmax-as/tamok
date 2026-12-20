import Foundation
import TamokProtocol

extension ClientConnection {
  /// The registry holds the provider's latest cached badge. This read never refreshes it or runs gh.
  func readPullRequest(requestId: String, sessionId: String) async {
    let id = String(requestId.prefix(128))
    do {
      guard let session = await server.registry.session(sessionId) else { throw SourceError.unknownSession(sessionId) }
      let badge = session.inboxRow?.pullRequest.map(PullRequestDetails.sanitized)
      let reply = ServerFrame.pullRequestDetails(requestId: id, sessionId: sessionId, badge: badge)
      guard let encoded = Self.encode(reply), encoded.utf8.count <= WireLimits.maxFrameBytes else {
        throw WireError(code: .tooLarge, message: "The pull request details are too large.")
      }
      outbox.yield(reply)
      outbox.yield(.writeResult(requestId: id, error: nil))
    } catch {
      outbox.yield(.writeResult(requestId: id, error: Self.wireError(error)))
    }
  }
}
