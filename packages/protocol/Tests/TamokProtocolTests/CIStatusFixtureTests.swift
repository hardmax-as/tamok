import Foundation
@testable import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct CIStatusFixtureTests {
  @Test func detailedBadgeMatchesGolden() throws {
    try GoldenFixture.assert(PullRequestBadge(
      number: 22, state: .open, checks: .failing, url: "https://github.com/example/shop/pull/22",
      title: "Fix checkout", failingCount: 1,
      checkRuns: [PullRequestCICheck(
        name: "Unit tests",
        state: .failing,
        durationSeconds: 120,
        url: "https://github.com/example/shop/actions/runs/1"
      )],
      metadata: PullRequestMetadata(
        body: "## Summary\n\nFix **checkout**.", bodyTruncated: false,
        labels: ["bug"], author: "octocat", baseBranch: "main", headBranch: "fix/checkout",
        reviewDecision: .changesRequested
      )
    ), file: "ci-badge.v1.json")
  }

  @Test func legacyBadgeHasNoDetails() throws {
    let badge = try WireCoding.decoder().decode(
      PullRequestBadge.self,
      from: Data(#"{"number":22,"state":"open"}"#.utf8)
    )
    #expect(badge.title == nil && badge.failingCount == nil && badge.checkRuns == nil && badge.metadata == nil)
  }

  @Test func futureReviewDecisionIsReadable() throws {
    let metadata = try WireCoding.decoder().decode(
      PullRequestMetadata.self, from: Data(#"{"reviewDecision":"future"}"#.utf8)
    )
    #expect(metadata.reviewDecision == .unknown)
  }
}
