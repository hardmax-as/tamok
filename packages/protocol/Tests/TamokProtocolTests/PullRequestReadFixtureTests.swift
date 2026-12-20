import Foundation
@testable import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct PullRequestReadFixtureTests {
  @Test func readAndReplyMatchGolden() throws {
    try GoldenFixture.assert(
      ClientFrame.readPullRequest(requestId: "pr-1", sessionId: "fixture:ci"), file: "pr-read.v1.json"
    )
    try GoldenFixture.assert(ServerFrame.pullRequestDetails(
      requestId: "pr-1", sessionId: "fixture:ci",
      badge: PullRequestBadge(number: 22, state: .open, checks: .passing, title: "Fix checkout")
    ), file: "pr-details.v1.json")
  }

  @Test func detailsAreBoundedAndDoNotChangeTheSessionSequence() {
    let raw = PullRequestBadge(
      number: 22, state: .open,
      checkRuns: Array(
        repeating: PullRequestCICheck(name: "test", state: .passing, durationSeconds: .infinity),
        count: 90
      ),
      metadata: PullRequestMetadata(
        body: String(repeating: "🧪", count: 20000),
        author: String(repeating: "a", count: 200)
      )
    )
    let safe = PullRequestDetails.sanitized(raw)
    #expect(safe.metadata?.body?.utf8.count == 20 * 1024)
    #expect(safe.metadata?.bodyTruncated == true)
    #expect(safe.metadata?.author?.count == 80)
    #expect(safe.checkRuns?.count == WireLimits.maxPullRequestChecks)
    #expect(safe.checkRuns?.allSatisfy { $0.durationSeconds == nil } == true)
    #expect(ServerFrame.pullRequestDetails(requestId: "r", sessionId: "s", badge: safe).seq == nil)
  }
}
