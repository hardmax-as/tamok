import TamokProtocol
import Testing

/// One rule for a PR's combined checks, shared by the host's badges and the Workspace sidebar (TAM-157).
@Suite(.timeLimit(.minutes(5)))
struct PullRequestChecksRollupTests {
  typealias Checks = PullRequestBadge.Checks

  @Test func noResultsMeansNoChecks() {
    #expect(Checks.rollup([String]()) == nil)
  }

  @Test func anyFailureWinsOverPendingAndPassing() {
    #expect(Checks.rollup(["SUCCESS", "PENDING", "failure"]) == .failing)
    #expect(Checks.rollup(["SKIPPED", "TIMED_OUT"]) == .failing)
    #expect(Checks.rollup(["ERROR"]) == .failing)
  }

  @Test func unfinishedWithoutFailureIsPending() {
    #expect(Checks.rollup(["SUCCESS", "IN_PROGRESS"]) == .pending)
    #expect(Checks.rollup(["EXPECTED"]) == .pending)
    #expect(Checks.rollup([""]) == .pending)
  }

  @Test func passedSkippedAndNeutralArePassing() {
    #expect(Checks.rollup(["SUCCESS", "SKIPPED", "NEUTRAL"]) == .passing)
  }

  /// A commit status (`local-ci`) has only `state`; a check run reports `conclusion` once completed.
  @Test func resultPrefersConclusionThenStateThenStatus() {
    #expect(Checks.result(conclusion: nil, state: "success", status: nil) == "SUCCESS")
    #expect(Checks.result(conclusion: "FAILURE", state: nil, status: "COMPLETED") == "FAILURE")
    #expect(Checks.result(conclusion: "", state: nil, status: "IN_PROGRESS") == "IN_PROGRESS")
    #expect(Checks.result(conclusion: nil, state: nil, status: nil) == "")
  }

  @Test func commitStatusAloneCountsAsChecks() {
    let localCI = Checks.result(conclusion: nil, state: "PENDING", status: nil)
    #expect(Checks.rollup([localCI]) == .pending)
    #expect(Checks.rollup([Checks.result(conclusion: nil, state: "SUCCESS", status: nil)]) == .passing)
    #expect(Checks.rollup([Checks.result(conclusion: nil, state: "FAILURE", status: nil)]) == .failing)
  }
}
