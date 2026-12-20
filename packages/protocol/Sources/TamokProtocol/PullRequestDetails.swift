import Foundation

/// Bounds the separately requested detail payload on both sides of the connection.
public enum PullRequestDetails {
  public static let maxBodyBytes = 20 * 1024

  public static func cappedBody(_ text: String) -> String {
    var bytes = Array(text.utf8.prefix(maxBodyBytes))
    while !bytes.isEmpty {
      if let text = String(bytes: bytes, encoding: .utf8) {
        return text
      }
      bytes.removeLast()
    }
    return ""
  }

  public static func sanitized(_ badge: PullRequestBadge) -> PullRequestBadge {
    var copy = badge
    copy.title = badge.title.map { String($0.prefix(240)) }
    copy.url = safeURL(badge.url)
    copy.checkRuns = badge.checkRuns.map { checks in
      checks.prefix(WireLimits.maxPullRequestChecks).map { check in
        var check = check
        check.name = String(check.name.prefix(80))
        check.url = safeURL(check.url)
        if let duration = check.durationSeconds, !duration.isFinite || duration < 0 || duration >= 31_536_000 {
          check.durationSeconds = nil
        }
        return check
      }
    }
    if var metadata = badge.metadata {
      if let body = metadata.body {
        metadata.bodyTruncated = metadata.bodyTruncated == true || body.utf8.count > maxBodyBytes
        metadata.body = cappedBody(body)
      }
      metadata.labels = metadata.labels.map { Array($0.prefix(32)).map { String($0.prefix(80)) } }
      metadata.author = metadata.author.map { String($0.prefix(80)) }
      metadata.baseBranch = metadata.baseBranch.map { String($0.prefix(200)) }
      metadata.headBranch = metadata.headBranch.map { String($0.prefix(200)) }
      copy.metadata = metadata
    }
    return copy
  }

  private static func safeURL(_ text: String?) -> String? {
    guard let text, text.count <= 512, !text.contains(where: \.isWhitespace),
          let url = URL(string: text), url.scheme == "https", url.host != nil,
          url.user == nil, url.password == nil else { return nil }
    return text
  }
}

public extension ServerFrame {
  /// Only the wire copy loses details. The registry and notification observer keep the full cached reading.
  var withCompactPullRequests: ServerFrame {
    switch self {
    case let .snapshot(seq, sessions): .snapshot(seq: seq, sessions: sessions.map(Self.compact))
    case let .sessionUpdated(seq, session): .sessionUpdated(seq: seq, session: Self.compact(session))
    case let .worktreeCleanup(requestId, report): .worktreeCleanup(requestId: requestId, report: report.sanitized())
    default: self
    }
  }

  private static func compact(_ session: SessionSummary) -> SessionSummary {
    var session = session
    if var badge = session.inboxRow?.pullRequest {
      badge.metadata = nil
      badge.checkRuns = nil
      badge.detailsAvailable = true
      session.inboxRow?.pullRequest = badge
    }
    return session
  }
}
