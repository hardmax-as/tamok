import Foundation
import TamokProtocol

/// Bounds untrusted PR metadata before it enters the cache or the phone's Markdown renderer.
enum PullRequestMetadataParser {
  static let maxBodyBytes = PullRequestDetails.maxBodyBytes

  static func parse(_ object: [String: Any]) -> PullRequestMetadata? {
    let keys = ["body", "labels", "author", "baseRefName", "headRefName", "reviewDecision"]
    guard keys.contains(where: { object[$0] != nil }) else { return nil }
    let body = object["body"] as? String
    let labels = (object["labels"] as? [[String: Any]]).map { labels in
      labels.prefix(32).compactMap { ($0["name"] as? String).map { String($0.prefix(80)) } }
    }
    let author = (object["author"] as? [String: Any])?["login"] as? String
    return PullRequestMetadata(
      body: body.map(PullRequestDetails.cappedBody), bodyTruncated: body.map { $0.utf8.count > maxBodyBytes },
      labels: labels, author: author.map { String($0.prefix(80)) },
      baseBranch: (object["baseRefName"] as? String).map { String($0.prefix(200)) },
      headBranch: (object["headRefName"] as? String).map { String($0.prefix(200)) },
      reviewDecision: review(object["reviewDecision"] as? String)
    )
  }

  private static func review(_ value: String?) -> PullRequestMetadata.ReviewDecision? {
    switch value {
    case "APPROVED": .approved
    case "CHANGES_REQUESTED": .changesRequested
    case "REVIEW_REQUIRED": .reviewRequired
    case "", nil: nil
    default: .unknown
    }
  }
}
