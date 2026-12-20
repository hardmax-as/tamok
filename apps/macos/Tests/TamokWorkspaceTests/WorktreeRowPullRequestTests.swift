import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// The checkout row's icon, checks badge, tooltip, VoiceOver words and PR link (TAM-157).
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct WorktreeRowPullRequestTests {
  // MARK: - Row icon, badge and words

  @Test func iconFollowsThePullRequestState() {
    #expect(ElvSymbol(pullRequest: nil) == .branch)
    let expected: [PullRequestBadge.State: ElvSymbol] = [
      .open: .open, .merged: .merged, .draft: .draft, .closed: .closed, .unknown: .open,
    ]
    for (state, icon) in expected {
      #expect(ElvSymbol(pullRequest: state) == icon)
    }
  }

  @Test func hoverAndVoiceOverNameNumberTitleStateAndChecks() {
    let row = WorktreeRow(path: "/dev/app-x", branch: "feat/x", isDefault: false, title: "x")
    let status = WorktreeRowStatus(pullRequest: PullRequestBadge(
      number: 38, state: .open, checks: .pending, url: "https://github.com/example/app/pull/38", title: "Ship it"
    ))
    #expect(status.help(for: row) == "#38 Ship it\nOpen · checks running\n/dev/app-x")
    #expect(status.accessibilityLabel(for: row).contains("pull request 38, open, checks running"))
    #expect(WorktreeRowStatus().help(for: row) == "/dev/app-x")
    let merged = WorktreeRowStatus(pullRequest: PullRequestBadge(number: 9, state: .merged))
    #expect(merged.help(for: row) == "#9\nMerged\n/dev/app-x")
  }

  @Test func onlyHttpsLinksOpen() {
    #expect(PullRequestNumber.link(PullRequestBadge(number: 1, state: .open, url: "https://github.com/a/b/pull/1"))
      != nil)
    #expect(PullRequestNumber.link(PullRequestBadge(number: 1, state: .open, url: "http://github.com/a/b/pull/1"))
      == nil)
    #expect(PullRequestNumber.link(PullRequestBadge(number: 1, state: .open, url: "file:///etc/hosts")) == nil)
    #expect(PullRequestNumber.link(PullRequestBadge(number: 1, state: .open)) == nil)
  }
}
