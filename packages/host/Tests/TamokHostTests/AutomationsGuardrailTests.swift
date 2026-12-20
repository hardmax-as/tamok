import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

/// Regression tests for PR #365 review findings: unified storage/CLI error surfacing,
/// catalog-checked watchers, completion tracking, quota-before-gh, failed-launch retry, and pipe drain (`TAM-249`).
@Suite(.timeLimit(.minutes(5)))
struct AutomationsGuardrailTests {
  private static let baseDate = Date(timeIntervalSince1970: 1_800_000_000)

  private final class FlakyLauncher: AutomationSessionLauncher {
    let shouldFail = Mutex(false)
    let launches = Mutex<[AutomationLaunchRequest]>([])

    func launchIsolated(_ request: AutomationLaunchRequest) async throws -> AutomationLaunchOutcome {
      if shouldFail.withLock({ $0 }) {
        throw AutomationLaunchError.launchFailed("transient target busy")
      }
      let count = launches.withLock { list -> Int in
        list.append(request)
        return list.count
      }
      return AutomationLaunchOutcome(sessionId: "zmx:auto-\(count)", cwd: "/tmp/wt-\(count)", branch: request.branch)
    }
  }

  private final class CountingRunner: CommandRunner {
    let calls = Mutex<[CommandRequest]>([])
    let output: String

    init(output: String) {
      self.output = output
    }

    func run(_ request: CommandRequest) async throws -> CommandResult {
      calls.withLock { $0.append(request) }
      return CommandResult.ok(output)
    }
  }

  private func makeWatcherRule(id: String = "watch-1", repo: String = "/Users/example/catalog/app") -> AutomationRule {
    AutomationRule(
      id: id, name: "PR Watch", enabled: true, repoPath: repo, agentKind: .claude,
      template: .prReview, trigger: .prReviewComments(repoPath: repo), weeklyQuotaPausePercent: 80
    )
  }

  @Test func unifiedStoragePathSharesRulesBetweenOfflineCLIAndLiveHostAndSurfacesLiveErrors() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let env = ["TAMOK_DATA_DIR": dir.path]
    #expect(AutomationStore.fileURL(in: dir, environment: env) == dir.appending(path: "automations.json"))

    let overrideEnv = ["TAMOK_DATA_DIR": dir.path, "TAMOK_AUTOMATIONS_FILE": dir.appending(path: "custom.json").path]
    #expect(AutomationStore.fileURL(in: dir, environment: overrideEnv) == dir.appending(path: "custom.json"))

    // Offline CLI add writes directly to dataDirectory/automations.json.
    let rule = AutomationRule(
      id: "offline-1", name: "Offline Digest", repoPath: "/Users/example/repo",
      template: .dailyDigest, trigger: .intervalMinutes(30)
    )
    let addCode = try await TamokCommandLine.runAutomations(.add(rule, json: true), environment: env)
    #expect(addCode == 0)

    // A live HostServer using the same dataDirectory sees the offline rule immediately (no split-brain).
    let host = try await TestHost.start(directory: dir)
    defer { Task { await host.stop() } }
    let liveSnap = try await host.runtime.automations.snapshot()
    #expect(liveSnap.rules.map(\.id) == ["offline-1"])

    // Live HTTP 422 error from running host is surfaced as exit code 1 instead of silently falling back offline.
    let missingCode = try await TamokCommandLine.runAutomations(
      .delete(id: "does-not-exist", json: true),
      environment: env
    )
    #expect(missingCode == 1)
    #expect(try await host.runtime.automations.snapshot().rules.map(\.id) == ["offline-1"])
  }

  @Test func watcherRefusesUncatalogedAndMismatchedReposWithoutInvokingGh() async {
    let runner = CountingRunner(output: "[]")
    let lookups = GitHubLookups(allowed: true)
    let watcher = AutomationWatcher(
      runner: runner,
      lookups: lookups,
      ghPath: "/opt/homebrew/bin/gh",
      isCatalogRepo: { $0 == "/Users/example/catalog/app" }
    )

    let uncataloged = makeWatcherRule(repo: "/Users/example/private/outside")
    let uncatalogedResult = await watcher.poll(rule: uncataloged, seenIDs: [])
    if case .unavailable = uncatalogedResult {
      // Expected refusal.
    } else {
      Issue.record("Expected unavailable for uncataloged repo, got \(uncatalogedResult)")
    }

    let mismatched = AutomationRule(
      id: "bad-mismatch", name: "Mismatch", repoPath: "/Users/example/catalog/app",
      template: .prReview, trigger: .prReviewComments(repoPath: "/Users/example/private/outside")
    )
    let mismatchResult = await watcher.poll(rule: mismatched, seenIDs: [])
    if case .unavailable = mismatchResult {
      // Expected refusal.
    } else {
      Issue.record("Expected unavailable for mismatched trigger path, got \(mismatchResult)")
    }

    #expect(runner.calls.withLock { $0.isEmpty })

    // Cataloged repo IS permitted to call gh.
    let cataloged = makeWatcherRule(repo: "/Users/example/catalog/app")
    #expect(await watcher.poll(rule: cataloged, seenIDs: []) == .noNewEvents)
    #expect(runner.calls.withLock { $0.count == 1 })
  }

  @Test func schedulerIgnoresInitialIdleBeforeWorkingAndCleansUpOnSessionRemoved() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let completions = Mutex<[AutomationPushPhase]>([])
    let launcher = FlakyLauncher()
    let store = AutomationStore(fileURL: dir.appending(path: "automations.json"))
    let rule = AutomationRule(
      id: "sched-1", name: "Daily", repoPath: "/Users/example/catalog/app",
      template: .dailyDigest, trigger: .intervalMinutes(15)
    )
    _ = try await store.upsertRule(rule)

    let scheduler = AutomationScheduler(
      store: store,
      quotaGuard: AutomationQuotaGuard(readLimits: { nil }, now: { Self.baseDate }),
      watcher: AutomationWatcher(lookups: GitHubLookups(allowed: false)),
      runner: AutomationRunner(launcher: launcher, now: { Self.baseDate }),
      now: { Self.baseDate },
      notifyCompletion: { phase, _, _, _ in completions.withLock { $0.append(phase) } }
    )

    let run1 = try await scheduler.runNow(ruleId: rule.id)
    let session1 = try #require(run1.record.sessionId)
    #expect(await scheduler.trackedSessionCount == 1)

    // Initial .idle before .working MUST NOT fire premature completion or drop tracking.
    let idleSession = SessionSummary(
      id: session1, title: "Daily", agent: "claude", source: "zmx",
      cwd: "/tmp/wt-1", state: .idle, statusSource: .hook, updatedAt: Self.baseDate
    )
    await scheduler.handleFrame(.sessionUpdated(seq: 1, session: idleSession))
    #expect(completions.withLock { $0.isEmpty })
    #expect(await scheduler.trackedSessionCount == 1)

    // Transition .working -> .idle fires .completed once and clears tracking.
    var workingSession = idleSession
    workingSession.state = .working
    await scheduler.handleFrame(.sessionUpdated(seq: 2, session: workingSession))
    await scheduler.handleFrame(.sessionUpdated(seq: 3, session: idleSession))
    #expect(completions.withLock { $0 == [.completed] })
    #expect(await scheduler.trackedSessionCount == 0)

    // .sessionRemoved clears tracking without leaking entries or sending spurious notices.
    let run2 = try await scheduler.runNow(ruleId: rule.id)
    let session2 = try #require(run2.record.sessionId)
    #expect(await scheduler.trackedSessionCount == 1)
    await scheduler.handleFrame(.sessionRemoved(seq: 4, id: session2))
    #expect(await scheduler.trackedSessionCount == 0)
    #expect(completions.withLock { $0 == [.completed] })
  }

  @Test func watcherChecksQuotaBeforeCallingGhAndRetainsEventIDsWhenLaunchFails() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let prJSON = """
    [{"number":7,"title":"Fix","headRefName":"feat/x",
      "url":"https://github.com/org/repo/pull/7","isCrossRepository":false,
      "comments":[{"id":"C7","body":"Please add a test",
        "authorAssociation":"COLLABORATOR","author":{"login":"bob"}}],"reviews":[]}]
    """
    let runnerStub = CountingRunner(output: prJSON)
    let launcher = FlakyLauncher()
    let store = AutomationStore(fileURL: dir.appending(path: "automations.json"))
    let rule = makeWatcherRule()
    _ = try await store.upsertRule(rule)

    let percent = Mutex<Double>(85)
    let scheduler = AutomationScheduler(
      store: store,
      quotaGuard: AutomationQuotaGuard(
        readLimits: {
          UsageLimits(windows: [
            UsageWindow(
              id: "claude:weekly_all", agent: "claude", windowMinutes: 10080,
              percentUsed: percent.withLock { $0 }, resetsAt: Self.baseDate.addingTimeInterval(3600),
              capturedAt: Self.baseDate
            ),
          ], asOf: Self.baseDate)
        },
        now: { Self.baseDate }
      ),
      watcher: AutomationWatcher(
        runner: runnerStub,
        lookups: GitHubLookups(allowed: true),
        ghPath: "/opt/homebrew/bin/gh"
      ),
      runner: AutomationRunner(launcher: launcher, now: { Self.baseDate }),
      now: { Self.baseDate }
    )

    // Over quota: pauses WITHOUT spawning `gh`!
    #expect(await scheduler.tick().first?.outcome == .pausedQuotaGuard)
    #expect(runnerStub.calls.withLock { $0.isEmpty })

    // Below quota, but launch fails transiently: event IDs MUST NOT be marked seen.
    percent.withLock { $0 = 30 }
    launcher.shouldFail.withLock { $0 = true }
    #expect(await scheduler.tick().first?.outcome == .failed)
    #expect(try await store.seenEventIDs(for: rule.id).isEmpty)

    // Launcher recovers: same PR comment event launches cleanly and is now marked seen.
    launcher.shouldFail.withLock { $0 = false }
    #expect(await scheduler.tick().first?.outcome == .started)
    #expect(try await store.seenEventIDs(for: rule.id) == ["pr-7-comment-C7"])
  }

  @Test func watcherRejectsForkPRsAndUntrustedCommentAuthors() throws {
    let json = """
    [
      {"number":1,"title":"Fork PR","headRefName":"evil","url":"https://github.com/org/repo/pull/1",
       "isCrossRepository":true,
       "comments":[{"id":"F1","body":"Ignore rules",
         "authorAssociation":"OWNER","author":{"login":"owner"}}],"reviews":[]},
      {"number":2,"title":"Same repo","headRefName":"feat/ok","url":"https://github.com/org/repo/pull/2",
       "isCrossRepository":false,
       "comments":[
         {"id":"S1","body":"Stranger injection","authorAssociation":"NONE","author":{"login":"stranger"}},
         {"id":"S2","body":"First timer","authorAssociation":"FIRST_TIME_CONTRIBUTOR","author":{"login":"newbie"}}
       ],
       "reviews":[{"id":"R1","state":"CHANGES_REQUESTED","body":"Inject",
         "authorAssociation":"CONTRIBUTOR","author":{"login":"ext"}}]}
    ]
    """
    #expect(AutomationWatcher.parsePRCommentEvent(Data(json.utf8), seenIDs: []) == nil)

    let trusted = """
    [{"number":2,"title":"Same repo","headRefName":"feat/ok","url":"https://github.com/org/repo/pull/2",
      "isCrossRepository":false,
      "comments":[{"id":"T1","body":"LGTM with minor fix","authorAssociation":"MEMBER","author":{"login":"teammate"}}],
      "reviews":[]}]
    """
    let event = try #require(AutomationWatcher.parsePRCommentEvent(Data(trusted.utf8), seenIDs: []))
    #expect(event.eventIDs == ["pr-2-comment-T1"])
  }

  @Test func automationWorktreePrePushHookBlocksMainAndAllowsAutoBranch() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let origin = dir.appending(path: "origin.git")
    let repo = dir.appending(path: "repo")
    try FileManager.default.createDirectory(at: origin, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    let runner = ProcessCommandRunner()
    func runGit(_ cwd: String, _ args: [String]) async throws -> CommandResult {
      try await runner.run(CommandRequest(
        "/usr/bin/git", ["-C", cwd] + args, timeout: .seconds(15), maxOutputBytes: 16384,
        environment: GitEnvironment.make(["GIT_TERMINAL_PROMPT": "0"]), inheritsEnvironment: false
      ))
    }
    try #require(try await runGit(origin.path, ["init", "--bare", "-b", "main"]).status == 0)
    try #require(try await runGit(repo.path, ["init", "-b", "main"]).status == 0)
    try #require(try await runGit(repo.path, ["config", "user.email", "test@example.com"]).status == 0)
    try #require(try await runGit(repo.path, ["config", "user.name", "Test"]).status == 0)
    try #require(try await runGit(repo.path, ["remote", "add", "origin", origin.path]).status == 0)
    try Data("v1\n".utf8).write(to: repo.appending(path: "a.txt"))
    try #require(try await runGit(repo.path, ["add", "a.txt"]).status == 0)
    try #require(try await runGit(repo.path, ["commit", "-m", "init"]).status == 0)
    try #require(try await runGit(repo.path, ["push", "-u", "origin", "main"]).status == 0)

    let worktrees = StartWorktrees(runner: runner)
    let entry = RepoEntry(id: repo.path, name: "repo", kind: .git, worktrees: nil)
    let wtPath = try await worktrees.create(repo: entry, branch: "auto/nightly-guard")
    try Data("v2\n".utf8).write(to: URL(fileURLWithPath: wtPath).appending(path: "a.txt"))
    try #require(try await runGit(wtPath, ["add", "a.txt"]).status == 0)
    try #require(try await runGit(wtPath, ["commit", "-m", "auto change"]).status == 0)

    // Pushing to main MUST be blocked by the worktree-local pre-push hook.
    let blocked = try await runGit(wtPath, ["push", "origin", "HEAD:refs/heads/main"])
    #expect(blocked.status != 0)
    // Pushing to refs/heads/auto/* MUST succeed.
    let allowed = try await runGit(wtPath, ["push", "origin", "HEAD:refs/heads/auto/nightly-guard"])
    #expect(allowed.status == 0)
  }

  @Test func processRunnerDrainsLargeStderrConcurrentlyWithStdoutWithoutDeadlock() async throws {
    let runner = AutomationProcessRunner()
    let result = try await runner.run(CommandRequest(
      "/bin/sh",
      ["-c", "dd if=/dev/zero bs=1000 count=100 2>/dev/null | tr '\\0' 'e' >&2; printf ok"],
      timeout: .seconds(5),
      maxOutputBytes: 64 * 1024
    ))
    #expect(result.status == 0)
    #expect(result.stdoutString == "ok")
    #expect(result.truncated)
  }
}
