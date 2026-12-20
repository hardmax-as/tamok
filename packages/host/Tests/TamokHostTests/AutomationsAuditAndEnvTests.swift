import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Audit-log and `gh` subprocess environment isolation tests for automations (`TAM-249`).
@Suite(.timeLimit(.minutes(5)))
struct AutomationsAuditAndEnvTests {
  private static let baseDate = Date(timeIntervalSince1970: 1_800_000_000)

  private final class RecordingLauncher: AutomationSessionLauncher {
    let shouldFail = Mutex(false)

    func launchIsolated(_ request: AutomationLaunchRequest) async throws -> AutomationLaunchOutcome {
      if shouldFail.withLock({ $0 }) {
        throw AutomationLaunchError.launchFailed("transient target busy")
      }
      return AutomationLaunchOutcome(sessionId: "zmx:auto-1", cwd: "/tmp/wt-1", branch: request.branch)
    }
  }

  private final class RecordingRunner: CommandRunner {
    let calls = Mutex<[CommandRequest]>([])

    func run(_ request: CommandRequest) async throws -> CommandResult {
      calls.withLock { $0.append(request) }
      return CommandResult.ok("[]")
    }
  }

  private static let poisonedEnvironment: [String: String] = [
    "PATH": "/usr/bin:/opt/homebrew/bin",
    "HOME": "/Users/example",
    "GH_TOKEN": "gho_testtoken1234",
    "GITHUB_TOKEN": "ghp_testtoken5678",
    "GH_CONFIG_DIR": "/Users/example/.config/gh",
    "GIT_DIR": "/tmp/evil/.git",
    "GIT_WORK_TREE": "/tmp/evil",
    "GIT_INDEX_FILE": "/tmp/evil/index",
    "GIT_OBJECT_DIRECTORY": "/tmp/evil/objects",
    "GIT_ALTERNATE_OBJECT_DIRECTORIES": "/tmp/evil/alt",
    "GIT_CONFIG_PARAMETERS": "'core.sshCommand=evil'",
    "GIT_CONFIG_COUNT": "1",
    "GIT_CONFIG_GLOBAL": "/tmp/evil/gitconfig",
    "GH_REPO": "attacker/other-repo",
    "AWS_SECRET_ACCESS_KEY": "must-not-inherit",
  ]

  @Test func sanitizedGhEnvironmentStripsGitAndRepoOverridesWhileKeepingAuth() {
    let sanitized = AutomationWatcher.sanitizedGhEnvironment(from: Self.poisonedEnvironment)
    for stripped in [
      "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY",
      "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_CONFIG_PARAMETERS", "GIT_CONFIG_COUNT",
      "GIT_CONFIG_GLOBAL", "GH_REPO", "AWS_SECRET_ACCESS_KEY",
    ] {
      #expect(sanitized[stripped] == nil, "should strip \(stripped)")
    }
    #expect(sanitized["PATH"] == "/usr/bin:/opt/homebrew/bin")
    #expect(sanitized["HOME"] == "/Users/example")
    #expect(sanitized["GH_TOKEN"] == "gho_testtoken1234")
    #expect(sanitized["GITHUB_TOKEN"] == "ghp_testtoken5678")
    #expect(sanitized["GH_CONFIG_DIR"] == "/Users/example/.config/gh")
    #expect(sanitized["GH_PROMPT_DISABLED"] == "1")
    #expect(sanitized["GH_NO_UPDATE_NOTIFIER"] == "1")
    #expect(sanitized["NO_COLOR"] == "1")
  }

  @Test func watcherPollsGhWithNonInheritedSanitizedEnvironment() async {
    let runner = RecordingRunner()
    let watcher = AutomationWatcher(
      runner: runner,
      lookups: GitHubLookups(allowed: true),
      ghPath: "/opt/homebrew/bin/gh",
      hostEnvironment: Self.poisonedEnvironment
    )
    let repo = "/Users/example/catalog/app"
    let prRule = AutomationRule(
      id: "pr-env", name: "PR Watch", enabled: true, repoPath: repo,
      agentKind: .claude, template: .prReview, trigger: .prReviewComments(repoPath: repo)
    )
    let ciRule = AutomationRule(
      id: "ci-env", name: "CI Watch", enabled: true, repoPath: repo,
      agentKind: .claude, template: .bugReproduction, trigger: .ciFailure(repoPath: repo)
    )
    #expect(await watcher.poll(rule: prRule, seenIDs: []) == .noNewEvents)
    #expect(await watcher.poll(rule: ciRule, seenIDs: []) == .noNewEvents)

    let requests = runner.calls.withLock { $0 }
    #expect(requests.count == 2)
    for req in requests {
      #expect(!req.inheritsEnvironment)
      #expect(req.environment["GIT_DIR"] == nil)
      #expect(req.environment["GH_REPO"] == nil)
      #expect(req.environment["GH_TOKEN"] == "gho_testtoken1234")
      #expect(req.environment["GH_PROMPT_DISABLED"] == "1")
    }
  }

  @Test func runnerAuditsLaunchSuccessAndFailureWithRuleAndBranchDetails() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let audit = AuditLog(directory: dir)
    let launcher = RecordingLauncher()
    let runner = AutomationRunner(
      launcher: launcher, audit: audit, now: { Self.baseDate }, makeRunID: { "abcdef123456" }
    )
    let rule = AutomationRule(
      id: "audit-rule", name: "Nightly", repoPath: "/Users/example/catalog/app",
      template: .dailyDigest, trigger: .intervalMinutes(60)
    )

    let started = await runner.execute(rule: rule, actorId: "automation:schedule")
    #expect(started.outcome == .started)
    launcher.shouldFail.withLock { $0 = true }
    let failed = await runner.execute(rule: rule, actorId: "dev-9")
    #expect(failed.outcome == .failed)

    let outcomes = await audit.outcomes().filter { $0.kind == .automationLaunch }
    #expect(outcomes.count == 2)
    #expect(outcomes[0].deviceId == "automation:schedule")
    #expect(outcomes[0].result == "ok")
    #expect(outcomes[0].sessionId == "zmx:auto-1")
    #expect(outcomes[0].detail?.contains("rule=audit-rule") == true)
    #expect(outcomes[0].detail?.contains("trigger=intervalMinutes") == true)
    #expect(outcomes[0].detail?.contains("repo=/Users/example/catalog/app") == true)
    #expect(outcomes[0].detail?.contains("branch=auto/") == true)
    #expect(outcomes[1].deviceId == "dev-9")
    #expect(outcomes[1].result == WireErrorCode.adapterFailed.rawValue)
    #expect(outcomes[1].detail?.contains("reason=launchFailed") == true)
  }

  @Test func httpMutationsAppendAutomationRuleAuditEntries() async throws {
    let rule = AutomationRule(
      id: "audit-rule", name: "Nightly", repoPath: "/Users/example/catalog/app",
      template: .dailyDigest, trigger: .intervalMinutes(60)
    )
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let headers = ["Authorization": "Bearer \(device.token)"]

    let (_, upsertResp) = try await host.post(
      "/v1/automations", body: WireCoding.wireEncoder().encode(rule), headers: headers
    )
    #expect(upsertResp.statusCode == 200)
    let (_, toggleResp) = try await host.post(
      "/v1/automations/\(rule.id)/toggle",
      body: WireCoding.wireEncoder().encode(AutomationToggleRequest(enabled: false)),
      headers: headers
    )
    #expect(toggleResp.statusCode == 200)
    var deleteReq = URLRequest(url: host.base.appendingPathComponent("/v1/automations/\(rule.id)"))
    deleteReq.httpMethod = "DELETE"
    deleteReq.setValue("Bearer \(device.token)", forHTTPHeaderField: "Authorization")
    let (_, rawDelResp) = try await URLSession.shared.data(for: deleteReq)
    #expect((rawDelResp as? HTTPURLResponse)?.statusCode == 200)

    let outcomes = await host.runtime.audit.outcomes().filter { $0.kind == .automationRule }
    #expect(outcomes.count == 3)
    #expect(outcomes.allSatisfy { $0.deviceId == device.deviceId && $0.result == "ok" })
    #expect(outcomes[0].detail?.contains("upsert rule=audit-rule") == true)
    #expect(outcomes[1].detail?.contains("toggle rule=audit-rule enabled=false") == true)
    #expect(outcomes[2].detail?.contains("delete rule=audit-rule") == true)
  }
}
