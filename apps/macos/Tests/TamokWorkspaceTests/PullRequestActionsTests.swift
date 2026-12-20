import Foundation
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// PR/CI inspector actions: argv-only `gh` invocations with validated IDs, bounded CI logs,
/// and a store that only acts when one of its methods is called from an explicit click.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct PullRequestActionsTests {
  private let sha = String(repeating: "ab", count: 20)

  @Test func buildsArgvForEveryActionWithValidatedIDsOnly() {
    #expect(PullRequestAction.merge(number: 42, strategy: .squash, headSHA: sha).arguments
      == ["pr", "merge", "42", "--squash", "--match-head-commit", sha])
    #expect(PullRequestAction.merge(number: 7, strategy: .merge, headSHA: nil).arguments
      == ["pr", "merge", "7", "--merge"])
    #expect(PullRequestAction.merge(number: 7, strategy: .rebase, headSHA: "not-a-sha; rm -rf /").arguments
      == ["pr", "merge", "7", "--rebase"])
    #expect(PullRequestAction.markReady(number: 3).arguments == ["pr", "ready", "3"])
    #expect(PullRequestAction.close(number: 3).arguments == ["pr", "close", "3"])
    #expect(PullRequestAction.rerunFailed(runID: 987_654).arguments == ["run", "rerun", "987654", "--failed"])
    #expect(PullRequestAction.failedLog(runID: 987_654).arguments == ["run", "view", "987654", "--log-failed"])

    for invalid in [0, -1, PullRequestActionLimits.maxPullRequestNumber] {
      #expect(PullRequestAction.merge(number: invalid, strategy: .merge, headSHA: nil).arguments == nil)
      #expect(PullRequestAction.markReady(number: invalid).arguments == nil)
      #expect(PullRequestAction.close(number: invalid).arguments == nil)
    }
    #expect(PullRequestAction.rerunFailed(runID: 0).arguments == nil)
    #expect(PullRequestAction.failedLog(runID: PullRequestActionLimits.maxRunID).arguments == nil)
    #expect(PullRequestMergeStrategy.squash.actionStrategy == .squash)
    #expect(PullRequestMergeStrategy.rebase.confirmationVerb == "Rebase and merge")
  }

  @Test func parsesRunIDsOnlyFromHTTPSActionsURLs() {
    func run(_ text: String) -> Int? {
      PullRequestActionValidation.actionsRunID(from: URL(string: text))
    }
    #expect(run("https://github.com/o/r/actions/runs/123456/job/789") == 123_456)
    #expect(run("https://github.com/o/r/actions/runs/42") == 42)
    #expect(run("http://github.com/o/r/actions/runs/42") == nil)
    #expect(run("https://github.com/o/r/runs/42") == nil)
    #expect(run("https://github.com/o/r/actions/runs/12a") == nil)
    #expect(run("https://github.com/o/r/actions/runs/99999999999999999999") == nil)
    #expect(run("https://github.com/o/r/pull/5/checks") == nil)
    #expect(PullRequestActionValidation.commitSHA(sha.uppercased()) == sha)
    #expect(PullRequestActionValidation.commitSHA("abc123") == nil)
    #expect(PullRequestActionValidation.commitSHA(String(repeating: "g", count: 40)) == nil)
  }

  @Test func detailParserKeepsHeadCommitAndDistinctFailedRuns() throws {
    let json = """
    {"number": 12, "title": "Fix", "state": "OPEN", "isDraft": false, "url": "https://github.com/o/r/pull/12",
     "baseRefName": "main", "headRefName": "feat/x", "headRefOid": "\(sha)",
     "statusCheckRollup": [
       {"name": "build", "conclusion": "FAILURE", "detailsUrl": "https://github.com/o/r/actions/runs/11/job/1"},
       {"name": "test", "conclusion": "FAILURE", "detailsUrl": "https://github.com/o/r/actions/runs/11/job/2"},
       {"name": "lint", "conclusion": "FAILURE", "detailsUrl": "https://github.com/o/r/actions/runs/22/job/3"},
       {"name": "docs", "conclusion": "SUCCESS", "detailsUrl": "https://github.com/o/r/actions/runs/33/job/4"},
       {"name": "ext", "conclusion": "FAILURE", "detailsUrl": "https://ci.example.com/build/5"}
     ]}
    """
    let detail = try #require(PullRequestDetailParser.parse(Data(json.utf8)))
    #expect(detail.headRefOid == sha)
    #expect(detail.failedRunIDs == [11, 22])
    #expect(detail.checks.first?.runID == 11)
    #expect(PullRequestDetailParser.fields.contains("headRefOid"))
  }

  @Test func failedLogsAreSanitisedAndCappedToTheTail() {
    let noisy = "\u{1B}[31mError:\u{1B}[0m boom\r\n\u{1B}]52;c;ZXZpbA==\u{07}next\n"
    let section = FailedLogFormatter.section(runID: 5, raw: noisy, truncated: false)
    #expect(section.hasPrefix("=== Failed CI log: run 5 ==="))
    #expect(section.contains("Error: boom\nnext"))
    #expect(!section.contains("\u{1B}"))
    #expect(!section.contains("ZXZpbA"))

    let many = (1 ... 5000).map { "line \($0)" }.joined(separator: "\n")
    let capped = FailedLogFormatter.section(runID: 6, raw: many, truncated: false)
    #expect(capped.contains("earlier lines omitted"))
    #expect(capped.hasSuffix("line 5000"))
    #expect(!capped.contains("line 1\n"))

    let combined = FailedLogFormatter.combine([many, many], limit: 2000)
    #expect(combined.count <= 2000)
    #expect(combined.hasPrefix("[Log truncated to the last 2000 characters]"))
    #expect(combined.hasSuffix("line 5000"))

    let prompt = FailedLogFormatter.agentPrompt(pullRequest: 9, log: many)
    #expect(prompt.hasPrefix("CI failed on PR #9."))
    #expect(prompt.count < PullRequestActionLimits.maxAgentCharacters + 200)
  }

  @Test func storeActsOnlyOnMatchingStatesAndPassesTheConfiguredStrategy() async {
    let runner = RecordingRunner()
    let store = PullRequestActionStore(runner: runner)
    let open = detail(state: .open)
    let draft = detail(state: .draft)

    #expect(await store.merge(open, repository: "/repo", strategy: .squash))
    #expect(await runner.calls() == [.merge(number: 12, strategy: .squash, headSHA: sha)])
    #expect(store.feedback == .success("Merged PR #12."))

    #expect(await !(store.merge(draft, repository: "/repo", strategy: .merge)))
    #expect(await !(store.markReady(open, repository: "/repo")))
    #expect(await store.markReady(draft, repository: "/repo"))
    #expect(await store.close(draft, repository: "/repo"))
    #expect(await !(store.close(detail(state: .merged), repository: "/repo")))
    #expect(await runner.calls().count == 3)

    await runner.fail(with: "GraphQL: Pull request is not mergeable")
    #expect(await !(store.merge(open, repository: "/repo", strategy: .rebase)))
    #expect(store.feedback == .failure("GraphQL: Pull request is not mergeable"))
    #expect(store.running == nil)
  }

  @Test func rerunAndLogsTouchEveryFailedRunAndCacheTheLog() async {
    let runner = RecordingRunner()
    await runner.respond(with: "\u{1B}[1mstep failed\u{1B}[0m\n")
    let store = PullRequestActionStore(runner: runner)
    let failing = detail(state: .open, failedRuns: [101, 202])

    #expect(await store.rerunFailedJobs(failing, repository: "/repo"))
    #expect(await runner.calls() == [.rerunFailed(runID: 101), .rerunFailed(runID: 202)])

    let text = await store.fetchFailedLogs(failing, repository: "/repo")
    #expect(text?.contains("run 101") == true)
    #expect(text?.contains("run 202") == true)
    #expect(text?.contains("\u{1B}") == false)
    _ = await store.fetchFailedLogs(failing, repository: "/repo")
    #expect(await runner.calls().count == 4, "a second copy reuses the fetched log")

    #expect(await !(store.rerunFailedJobs(detail(state: .open), repository: "/repo")))
    #expect(await store.fetchFailedLogs(detail(state: .open), repository: "/repo") == nil)
    #expect(PullRequestActionStore(runner: nil).canRun == false)
  }

  @Test func ghRunnerPassesArgvVerbatimAndKeepsOnlyTheLogTail() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "tamok-gh-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let argvFile = dir.appending(path: "argv.txt")
    let script = """
    #!/bin/sh
    printf '%s\\n' "$@" > '\(argvFile.path)'
    if [ "$1" = "run" ] && [ "$2" = "view" ]; then
      i=0; while [ $i -lt 40000 ]; do echo "log line $i ................................"; i=$((i+1)); done
      exit 0
    fi
    if [ "$2" = "close" ]; then echo "permission denied \u{1B}[31m" >&2; exit 1; fi
    echo ok
    """
    let gh = dir.appending(path: "gh")
    try Data(script.utf8).write(to: gh)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh.path)
    let runner = GhPullRequestActionRunner(ghPath: gh.path)

    let merged = await runner.run(.merge(number: 5, strategy: .squash, headSHA: sha), repository: dir.path)
    #expect(merged == .succeeded(output: "ok\n", truncated: false))
    let argv = try String(contentsOf: argvFile, encoding: .utf8)
    #expect(argv == "pr\nmerge\n5\n--squash\n--match-head-commit\n\(sha)\n")

    let closed = await runner.run(.close(number: 5), repository: dir.path)
    #expect(closed == .failed("permission denied"))

    guard case let .succeeded(log, truncated) = await runner.run(.failedLog(runID: 77), repository: dir.path) else {
      Issue.record("expected the log to succeed")
      return
    }
    #expect(truncated)
    #expect(log.utf8.count <= PullRequestActionLimits.maxLogFetchBytes)
    #expect(log.contains("log line 39999"))
    #expect(await runner.run(.close(number: 0), repository: dir.path) == .failed(
      "Refused: invalid pull request or run ID."
    ))
  }

  @Test func mergeConfirmationNamesStrategyTargetHeadAndPostMergeAction() {
    let settings = ResolvedRepositorySettings(
      baseBranch: nil, copyIgnoredFiles: false, copyUntrackedFiles: false, defaultDirectory: nil,
      gitForge: .automatic, mergeStrategy: .squash, postMergeAction: .markForCleanup
    )
    let message = PullRequestActionsCard.mergeMessage(detail: detail(state: .open, failedRuns: [1]), settings: settings)
    #expect(message.contains("Strategy: Squash"))
    #expect(message.contains("Into: main ← feat/x"))
    #expect(message.contains("Head commit: ababab"))
    #expect(message.contains("Checks: 1 failing"))
    #expect(message.contains("After merge: Highlight for cleanup"))
  }

  private func detail(state: PullRequestBadge.State, failedRuns: [Int] = []) -> TamokWorkspace.PullRequestDetail {
    let checks = failedRuns.enumerated().map { index, run in
      PullRequestCheckItem(
        id: "\(index)", name: "job \(index)", detail: nil, outcome: .failed,
        url: URL(string: "https://github.com/o/r/actions/runs/\(run)/job/\(index)"), runID: run
      )
    }
    return TamokWorkspace.PullRequestDetail(
      number: 12, title: "Fix", state: state, url: nil, baseRefName: "main", headRefName: "feat/x",
      author: nil, commitCount: 1, additions: 1, deletions: 0, checks: checks, headRefOid: sha
    )
  }
}

/// Records every action and answers with a configurable result.
private actor RecordingRunner: PullRequestActionRunning {
  private var recorded: [PullRequestAction] = []
  private var result = PullRequestActionResult.succeeded(output: "", truncated: false)

  func run(_ action: PullRequestAction, repository _: String) async -> PullRequestActionResult {
    recorded.append(action)
    return result
  }

  func calls() -> [PullRequestAction] {
    recorded
  }

  func fail(with message: String) {
    result = .failed(message)
  }

  func respond(with output: String) {
    result = .succeeded(output: output, truncated: false)
  }
}
