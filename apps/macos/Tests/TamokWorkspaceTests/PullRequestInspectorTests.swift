import Foundation
import Synchronization
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// Pull Request Inspector JSON parsing, check rollups, URL safety, opt-in gating, and caching (TAM-240).
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct PullRequestInspectorTests {
  static let sampleJSON = Data(#"""
  {
    "number": 240,
    "title": "Add \u001b[31mright-side\u001b[0m inspectors\nwith clean glass",
    "state": "OPEN",
    "isDraft": false,
    "url": "https://github.com/example/app/pull/240",
    "baseRefName": "main",
    "headRefName": "feat/tam-240-workspace-inspectors",
    "author": { "login": "octocat", "name": "The Octocat" },
    "commits": [{}, {}, {}],
    "additions": 412,
    "deletions": 28,
    "statusCheckRollup": [
      { "__typename": "CheckRun", "name": "swift-build", "workflowName": "CI", "status": "COMPLETED",
        "conclusion": "SUCCESS", "detailsUrl": "https://github.com/example/app/actions/runs/1" },
      { "__typename": "CheckRun", "name": "swift-lint", "workflowName": "CI", "status": "COMPLETED",
        "conclusion": "SUCCESS", "detailsUrl": "https://github.com/example/app/actions/runs/2" },
      { "__typename": "CheckRun", "name": "ios-snapshot", "workflowName": "CI", "status": "COMPLETED",
        "conclusion": "SKIPPED", "detailsUrl": "javascript:alert(1)" },
      { "__typename": "CheckRun", "name": "release-check", "workflowName": "Release", "status": "COMPLETED",
        "conclusion": "SKIPPED", "detailsUrl": "http://insecure.example.com/run" },
      { "__typename": "StatusContext", "context": "local-ci", "state": "SUCCESS",
        "targetUrl": "https://github.com/example/app/runs/3" }
    ]
  }
  """#.utf8)

  @Test func parsesDetailedPullRequestSanitizesTextAndValidatesURLs() throws {
    let detail = try #require(PullRequestDetailParser.parse(Self.sampleJSON))
    #expect(detail.number == 240)
    #expect(detail.title == "Add right-side inspectors with clean glass")
    #expect(!detail.title.contains("\u{1B}"))
    #expect(detail.state == .open)
    #expect(detail.url?.absoluteString == "https://github.com/example/app/pull/240")
    #expect(detail.baseRefName == "main")
    #expect(detail.headRefName == "feat/tam-240-workspace-inspectors")
    #expect(detail.author == "octocat")
    #expect(detail.commitCount == 3)
    #expect(detail.additions == 412)
    #expect(detail.deletions == 28)
    #expect(detail.checks.count == 5)
    #expect(detail.checks[0].outcome == .passed)
    #expect(detail.checks[0].detail == "CI")
    #expect(detail.checks[0].url?.absoluteString == "https://github.com/example/app/actions/runs/1")
    #expect(detail.checks[2].outcome == .skipped)
    #expect(detail.checks[2].url == nil)
    #expect(detail.checks[3].url == nil)
    #expect(detail.checks[4].name == "local-ci")
    #expect(detail.checks[4].outcome == .passed)
    #expect(detail.checkSummary.passed == 3)
    #expect(detail.checkSummary.skipped == 2)
    #expect(detail.checkSummary.overall == .passing)
    #expect(detail.checkSummary.description == "2 skipped, 3 successful")
  }

  @Test func rollupDistinguishesFailingPendingDraftAndUnsafePRLinks() throws {
    let data = Data(#"""
    {
      "number": 99,
      "title": "WIP checks",
      "state": "OPEN",
      "isDraft": true,
      "url": "file:///etc/passwd",
      "baseRefName": "main",
      "headRefName": "wip/checks",
      "author": { "name": "Ada" },
      "commits": [],
      "additions": -5,
      "deletions": 0,
      "statusCheckRollup": [
        { "name": "unit", "status": "COMPLETED", "conclusion": "FAILURE" },
        { "name": "e2e", "status": "IN_PROGRESS", "conclusion": "" },
        { "name": "docs", "status": "COMPLETED", "conclusion": "NEUTRAL" },
        { "context": "local-ci", "state": "PENDING" }
      ]
    }
    """#.utf8)
    let detail = try #require(PullRequestDetailParser.parse(data))
    #expect(detail.state == .draft)
    #expect(detail.url == nil)
    #expect(detail.author == "Ada")
    #expect(detail.additions == 0)
    #expect(detail.checkSummary.failed == 1)
    #expect(detail.checkSummary.pending == 2)
    #expect(detail.checkSummary.neutral == 1)
    #expect(detail.checkSummary.overall == .failing)
    #expect(detail.checkSummary.description == "1 failing, 2 pending, 1 neutral")
  }

  @Test func branchValidationRejectsFlagInjectionAndMissingPRStderrDetected() {
    #expect(GhPullRequestDetailLookup.validBranch("feat/tam-240-workspace-inspectors"))
    #expect(!GhPullRequestDetailLookup.validBranch("--web"))
    #expect(!GhPullRequestDetailLookup.validBranch("-R"))
    #expect(!GhPullRequestDetailLookup.validBranch(""))
    #expect(!GhPullRequestDetailLookup.validBranch("feat/line\nbreak"))
    #expect(PullRequestDetailParser.isMissingPullRequest(
      stderr: Data("no pull requests found for branch \"feat/new\"".utf8)
    ))
    #expect(!PullRequestDetailParser.isMissingPullRequest(
      stderr: Data("HTTP 401: Bad credentials".utf8)
    ))
  }

  @Test func storeRespectsOptInCachesResultsAndClearsWhenTurnedOff() async throws {
    let clock = InspectorClock()
    let detail = try #require(PullRequestDetailParser.parse(Self.sampleJSON))
    let lookup = FakeDetailLookup(response: .found(detail))
    let store = PullRequestDetailStore(lookup: lookup, now: clock.read)

    // Opt-in off or undecided must never spawn a lookup.
    await store.load(repository: "/dev/app", branch: "feat/tam-240", optIn: .off)
    await store.load(repository: "/dev/app", branch: "feat/tam-240", optIn: .undecided)
    #expect(lookup.calls.isEmpty)

    // Default branches never spawn a lookup either.
    await store.load(repository: "/dev/app", branch: "main", optIn: .on)
    #expect(lookup.calls.isEmpty)
    #expect(store.state(repository: "/dev/app", branch: "main") == .noPullRequest)

    // Opt-in on fetches once and caches within TTL.
    await store.load(repository: "/dev/app", branch: "feat/tam-240", optIn: .on)
    #expect(lookup.calls.count == 1)
    #expect(store.state(repository: "/dev/app", branch: "feat/tam-240") == .loaded(detail))

    clock.advance(by: 30)
    await store.load(repository: "/dev/app", branch: "feat/tam-240", optIn: .on)
    #expect(lookup.calls.count == 1)

    // Explicit refresh bypasses TTL.
    await store.load(repository: "/dev/app", branch: "feat/tam-240", optIn: .on, force: true)
    #expect(lookup.calls.count == 2)

    // Turning opt-in off clears cached details immediately without calling gh.
    await store.load(repository: "/dev/app", branch: "feat/tam-240", optIn: .off)
    #expect(lookup.calls.count == 2)
    #expect(store.state(repository: "/dev/app", branch: "feat/tam-240") == .idle)
  }

  @Test func optInPromptProvidesActionableControlAcrossAllLocalHostStates() throws {
    // State 3: No paired local host live on this Mac — Workspace enables direct local `gh` lookups directly.
    let noHostBundled = PullRequestOptInAction.resolve(localHosts: [], hasBundledHelper: true)
    #expect(noHostBundled == .enableLocally)
    #expect(noHostBundled.buttonTitle == "Turn On GitHub Lookups")
    #expect(noHostBundled.accessibilityIdentifier == "inspector.pr.enableLookups")

    let noHostDev = PullRequestOptInAction.resolve(localHosts: [], hasBundledHelper: false)
    #expect(noHostDev == .enableLocally)
    #expect(noHostDev.buttonTitle == "Turn On GitHub Lookups")

    // State 2: Local host connected, waiting for hostSettings to sync.
    let pendingHost = try makeLoopbackHost(id: "mac-pending", settings: nil)
    let pending = PullRequestOptInAction.resolve(localHosts: [pendingHost], hasBundledHelper: true)
    #expect(pending == .enableOnHost(hostID: "mac-pending", settingsLoaded: false))
    #expect(pending.buttonTitle == "Turn On GitHub Lookups")
    #expect(pending.accessibilityIdentifier == "inspector.pr.enableLookups")

    // State 1: Local host connected with hostSettings loaded (preferred over a pending host).
    let settings = HostSettings(
      hostName: "Mac",
      pushEnabled: false,
      pushDone: false,
      pushPreview: false,
      pushLimits: false,
      njunisEnabled: false,
      githubLookups: false,
      asOf: Date()
    )
    let readyHost = try makeLoopbackHost(id: "mac-ready", settings: settings)
    let ready = PullRequestOptInAction.resolve(localHosts: [pendingHost, readyHost], hasBundledHelper: true)
    #expect(ready == .enableOnHost(hostID: "mac-ready", settingsLoaded: true))
    #expect(ready.buttonTitle == "Turn On GitHub Lookups")
    #expect(ready.accessibilityIdentifier == "inspector.pr.enableLookups")
  }

  @Test func ghAuthActionPrioritizesTerminalLaunchWhenLocalTerminalCanStart() {
    #expect(GhAuthActionView.canLaunchTerminal(state: .notAuthenticated, canStartLocalTerminal: true))
    #expect(!GhAuthActionView.canLaunchTerminal(state: .notAuthenticated, canStartLocalTerminal: false))
    #expect(!GhAuthActionView.canLaunchTerminal(state: .notInstalled, canStartLocalTerminal: true))
    #expect(GhAuthActionView.copyButtonTitle(copied: false, showsTerminalLaunch: true) == "Copy")
    #expect(GhAuthActionView.copyButtonTitle(copied: false, showsTerminalLaunch: false) == "Copy gh auth login")
    #expect(GhAuthActionView.copyButtonTitle(copied: true, showsTerminalLaunch: true) == "Copied")
  }

  private func makeLoopbackHost(id: String, settings: HostSettings?) throws -> WorkspaceHost {
    let endpoint = try HostEndpoint(userInput: "http://127.0.0.1:7680")
    let record = HostRecord(
      id: id,
      endpoint: endpoint,
      deviceId: "dev-\(id)",
      token: "token",
      hostName: id,
      pairedAt: Date()
    )
    let saved = SavedWorkspaceHost(id: id, endpoint: endpoint, record: record)
    let host = WorkspaceHost(
      saved: saved,
      remembered: false,
      session: URLSession(configuration: .ephemeral),
      makeTransport: { _, _ in WorkspaceTransport(record: record, session: URLSession(configuration: .ephemeral)) }
    )
    host.store.setConnection(.live)
    if let settings {
      host.store.apply(.settings(settings))
    }
    return host
  }
}

private final nonisolated class FakeDetailLookup: PullRequestDetailLookup, Sendable {
  private let state: Mutex<(response: PullRequestDetailResponse, calls: [(String, String)])>

  init(response: PullRequestDetailResponse) {
    state = Mutex((response, []))
  }

  var calls: [(String, String)] {
    state.withLock(\.calls)
  }

  func pullRequest(repository: String, branch: String) async -> PullRequestDetailResponse {
    state.withLock { box in
      box.calls.append((repository, branch))
      return box.response
    }
  }
}

private final class InspectorClock {
  var current = Date(timeIntervalSince1970: 1_796_700_000)

  func read() -> Date {
    current
  }

  func advance(by seconds: TimeInterval) {
    current = current.addingTimeInterval(seconds)
  }
}
