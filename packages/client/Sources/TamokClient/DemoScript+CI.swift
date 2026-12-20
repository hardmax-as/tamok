import TamokProtocol

nonisolated extension DemoScript {
  static func ciBadge(
    _ number: Int,
    state: PullRequestBadge.State,
    checks: PullRequestBadge.Checks
  ) -> PullRequestBadge {
    let checkState: PullRequestCheck.State = checks == .failing ? .failing : checks == .pending ? .pending : .passing
    return PullRequestBadge(
      number: number, state: state, checks: checks, url: "https://github.com/example/shop/pull/\(number)",
      title: "Improve checkout reliability", failingCount: checks == .failing ? 2 : 0,
      checkRuns: [
        PullRequestCICheck(
          name: "Unit tests",
          state: checkState,
          durationSeconds: checks == .pending ? nil : 120,
          url: "https://github.com/example/shop/actions/runs/1"
        ),
        PullRequestCICheck(
          name: "Lint",
          state: checkState,
          durationSeconds: checks == .pending ? nil : 30,
          url: "https://github.com/example/shop/actions/runs/2"
        ),
      ],
      metadata: PullRequestMetadata(
        body: "## Summary\n\nFix **checkout retries** and keep [the notes](https://example.com/notes) read-only.\n\n"
          + String(repeating: "- Keep the regression tests fast and reliable.\n", count: 18)
          + "\nEnd of the description.",
        bodyTruncated: false, labels: ["bug", "iOS"], author: "octocat",
        baseBranch: "main", headBranch: "fix/checkout",
        reviewDecision: checks == .passing ? .approved : checks == .failing ? .changesRequested : .reviewRequired
      )
    )
  }
}
