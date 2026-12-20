import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

/// The activity line from hooks (TAM-16), its merge in the registry, the PR provider (TAM-32) and the
/// host status source (TAM-21).
@Suite(.timeLimit(.minutes(5)))
struct InboxRowHookTests {
  @Test func preToolUseCarriesTheToolLine() throws {
    let body = JSONTest.data([
      "session_id": "s1", "hook_event_name": "PreToolUse", "cwd": "/tmp/app",
      "tool_name": "Bash", "tool_input": ["command": "pnpm test\n# second line", "description": "Run tests"],
    ])
    let event = try ClaudeHookEvent.parse(body)
    #expect(event.kind == .preToolUse)
    #expect(event.state == .working)
    #expect(event.clears == .none)
    #expect(event.activity == .set("$ pnpm test"))
  }

  @Test func turnBoundariesClearTheLineAndOtherEventsKeepIt() throws {
    func event(_ name: String) throws -> ClaudeHookEvent {
      try ClaudeHookEvent.parse(JSONTest.data(["session_id": "s1", "hook_event_name": name, "tool_name": "Bash"]))
    }
    #expect(try event("Stop").activity == .clear)
    #expect(try event("UserPromptSubmit").activity == .clear)
    #expect(try event("SessionEnd").activity == .clear)
    #expect(try event("PostToolUse").activity == .keep)
    #expect(try event("Notification").activity == .keep)
  }

  @Test func claudeAndCodexInstallersAddPreToolUse() {
    #expect(ClaudeHookInstaller.eventHooks.contains("PreToolUse"))
    #expect(CodexHookInstaller.events.contains("PreToolUse"))
  }

  @Test func composerRules() {
    let permission = PermissionRequest(
      id: "p", kind: .toolUse, tool: "Bash", summary: "Run npm test", detail: "npm test", askedAt: Date()
    )
    let question = PermissionRequest(
      id: "q", kind: .question, tool: "AskUserQuestion", summary: "Which cache?", detail: "", askedAt: Date()
    )
    #expect(InboxRowComposer.activityLine(
      state: .needsYou(reason: .permission), pending: permission, hookLine: "$ x", adapterLine: "y"
    ) == "awaiting permission · Run npm test")
    #expect(InboxRowComposer.activityLine(
      state: .needsYou(reason: .question), pending: question, hookLine: nil, adapterLine: nil
    ) == "awaiting answer · Which cache?")
    #expect(InboxRowComposer.activityLine(
      state: .needsYou(reason: .permission), pending: nil, hookLine: nil, adapterLine: nil
    ) == "awaiting permission")
    #expect(InboxRowComposer.activityLine(
      state: .needsYou(reason: .input), pending: nil, hookLine: "$ x", adapterLine: nil
    ) == nil)
    #expect(InboxRowComposer.activityLine(state: .working, pending: nil, hookLine: "$ a", adapterLine: "b") == "$ a")
    #expect(InboxRowComposer.activityLine(state: .working, pending: nil, hookLine: nil, adapterLine: "b") == "b")
    #expect(InboxRowComposer.activityLine(state: .idle, pending: nil, hookLine: "$ a", adapterLine: "b") == nil)
  }

  @Test func registryShowsTheHookLineWhileWorkingAndClearsItAtStop() async {
    let source = FixtureSource(id: "fixture")
    let now = Date()
    await source.add(SessionSummary(
      id: "auth", title: "Auth", agent: "claude", source: "fixture", cwd: "/tmp/auth", state: .idle,
      statusSource: .stateFile, updatedAt: now.addingTimeInterval(-60)
    ))
    let registry = SessionRegistry(refreshInterval: .seconds(60))
    await registry.register(source)
    await registry.start()
    defer { Task { await registry.stop() } }

    await registry.record(HookSignal(agentSessionID: "auth", state: .working, at: now, activity: .set("$ pnpm test")))
    #expect(await registry.session("fixture:auth")?.inboxRow?.activityLine == "$ pnpm test")
    // PostToolUse: still working, the line stays.
    await registry.record(HookSignal(agentSessionID: "auth", state: .working, at: now.addingTimeInterval(1)))
    #expect(await registry.session("fixture:auth")?.inboxRow?.activityLine == "$ pnpm test")
    await registry.record(HookSignal(
      agentSessionID: "auth",
      state: .idle,
      at: now.addingTimeInterval(2),
      activity: .clear
    ))
    #expect(await registry.session("fixture:auth")?.inboxRow?.activityLine == nil)
  }

  @Test func registryShowsAwaitingPermissionForAHeldPrompt() async throws {
    let broker = PermissionBroker(timeout: .seconds(30))
    let source = FixtureSource(id: "fixture")
    await source.add(SessionSummary(
      id: "auth", title: "Auth", agent: "claude", agentSessionID: "auth", source: "fixture", cwd: "/tmp/auth",
      state: .working,
      statusSource: .stateFile, updatedAt: Date()
    ))
    let registry = SessionRegistry(broker: broker, refreshInterval: .seconds(60))
    await registry.register(source)
    await registry.start()
    defer { Task { await registry.stop() } }
    let hook = ClaudePermissionHook(
      sessionID: "auth", cwd: "/tmp/auth", toolName: "Bash",
      toolInput: .object(["command": .string("npm test"), "description": .string("Run the tests")])
    )
    let held = Task { await broker.hold(hook, zmxSession: nil) }
    for _ in 0 ..< 100 where await registry.session("fixture:auth")?.pendingPermission == nil {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await registry.session("fixture:auth")?.inboxRow?.activityLine == "awaiting permission · Run the tests")
    await broker.shutdown()
    _ = await held.value
  }

  @Test func registryAddsThePullRequestBadge() async throws {
    let runner = FakeCommandRunner { request in
      request
        .executable == "/fake/gh" ?
        .ok(#"{"number":5,"state":"OPEN","isDraft":false,"url":"https://github.com/e/a/pull/5"}"#) : nil
    }
    let provider = PullRequestProvider(runner: runner, lookups: .fixtures(), ghPath: "/fake/gh")
    let source = FixtureSource(id: "fixture")
    await source.add(SessionSummary(
      id: "auth", title: "Auth", agent: "claude", source: "fixture", cwd: "/tmp/auth", state: .idle,
      statusSource: .stateFile, updatedAt: Date(), branch: "fix/login"
    ))
    let registry = SessionRegistry(refreshInterval: .seconds(60))
    await registry.use(pullRequests: provider)
    await registry.register(source)
    await registry.start()
    defer { Task { await registry.stop() } }
    for _ in 0 ..< 100 where await registry.session("fixture:auth")?.inboxRow?.pullRequest == nil {
      try await Task.sleep(for: .milliseconds(10))
      await registry.refreshAll()
    }
    #expect(await registry.session("fixture:auth")?.inboxRow?.pullRequest?.number == 5)
  }
}

@Suite(.timeLimit(.minutes(5)))
struct PullRequestProviderTests {
  final class Clock: Sendable {
    let value = Mutex(Date(timeIntervalSince1970: 1_795_795_200))
    func advance(_ seconds: TimeInterval) {
      value.withLock { $0 = $0.addingTimeInterval(seconds) }
    }
  }

  static func ghRunner(_ body: String = #"{"number":42,"state":"OPEN","isDraft":false,"statusCheckRollup":[]}"#)
    -> FakeCommandRunner
  {
    FakeCommandRunner { request in request.executable == "/fake/gh" ? .ok(body) : nil }
  }

  @Test func runsGhViewForTheBranchInTheWorktreeWithCaps() async throws {
    let runner = Self.ghRunner()
    let provider = PullRequestProvider(runner: runner, lookups: .fixtures(), ghPath: "/fake/gh")
    let badge = await provider.refreshNow(cwd: "/tmp/wt", branch: "feat/x")
    #expect(badge?.number == 42)
    let request = try #require(runner.requests.first)
    let fields = "number,title,state,isDraft,url,statusCheckRollup"
      + ",body,labels,author,baseRefName,headRefName,reviewDecision"
    #expect(request.arguments == ["pr", "view", "feat/x", "--json", fields])
    #expect(request.currentDirectory == "/tmp/wt")
    #expect(request.timeout <= .seconds(15))
    #expect(request.maxOutputBytes <= 512 * 1024)
    #expect(request.environment["GH_PROMPT_DISABLED"] == "1")
  }

  @Test func skipsDefaultBranchesAndMissingGh() async {
    let runner = Self.ghRunner()
    let provider = PullRequestProvider(runner: runner, lookups: .fixtures(), ghPath: "/fake/gh")
    for branch in ["main", "master", "develop", "dev"] {
      #expect(await provider.refreshNow(cwd: "/tmp/wt", branch: branch) == nil)
    }
    #expect(await provider.refreshNow(cwd: "/tmp/wt", branch: nil) == nil)
    #expect(runner.requests.isEmpty)
    let none = PullRequestProvider(runner: runner, lookups: .fixtures(), ghPath: nil)
    #expect(await none.refreshNow(cwd: "/tmp/wt", branch: "feat/x") == nil)
    #expect(none.badge(cwd: "/tmp/wt", branch: "feat/x") == nil)
    #expect(runner.requests.isEmpty)
  }

  @Test func failuresTruncationAndNoPRGiveNil() async {
    let failing = FakeCommandRunner { _ in CommandResult(
      status: 1,
      stdout: Data(),
      stderr: Data("no pull requests".utf8)
    ) }
    #expect(await PullRequestProvider(runner: failing, lookups: .fixtures(), ghPath: "/fake/gh").refreshNow(
      cwd: "/a",
      branch: "b"
    ) == nil)
    let truncated = FakeCommandRunner { _ in
      CommandResult(status: 0, stdout: Data(#"{"number":1,"state":"OPEN"}"#.utf8), truncated: true)
    }
    #expect(await PullRequestProvider(runner: truncated, lookups: .fixtures(), ghPath: "/fake/gh").refreshNow(
      cwd: "/a",
      branch: "b"
    ) == nil)
    let throwing = FakeCommandRunner { _ in nil }
    #expect(await PullRequestProvider(runner: throwing, lookups: .fixtures(), ghPath: "/fake/gh").refreshNow(
      cwd: "/a",
      branch: "b"
    ) == nil)
  }

  /// `badge` never waits for gh: it answers from the cache and refreshes in the background, at most once
  /// per TTL (60 s) per worktree and branch.
  @Test func cachesForTheTTL() async {
    let runner = Self.ghRunner()
    let clock = Clock()
    let provider = PullRequestProvider(
      runner: runner,
      lookups: .fixtures(),
      ghPath: "/fake/gh",
      ttl: 60,
      now: { clock.value.withLock { $0 } }
    )
    #expect(provider.badge(cwd: "/tmp/wt", branch: "feat/x") == nil, "first call never blocks on gh")
    await provider.waitForRefreshes()
    #expect(provider.badge(cwd: "/tmp/wt", branch: "feat/x")?.number == 42)
    clock.advance(30)
    _ = provider.badge(cwd: "/tmp/wt", branch: "feat/x")
    await provider.waitForRefreshes()
    #expect(runner.requests.count == 1)
    clock.advance(31)
    _ = provider.badge(cwd: "/tmp/wt", branch: "feat/x")
    await provider.waitForRefreshes()
    #expect(runner.requests.count == 2)
  }

  @Test func findsGhOnlyInKnownPlaces() {
    let found = PullRequestProvider.findGh(isExecutable: { $0 == "/usr/local/bin/gh" })
    #expect(found == "/usr/local/bin/gh")
    #expect(PullRequestProvider.findGh(isExecutable: { _ in false }) == nil)
  }
}

@Suite(.timeLimit(.minutes(5)))
struct HostStatusSourceTests {
  final class PowerBox: Sendable {
    let value = Mutex<HostPower?>(HostPower(onACPower: true, batteryPercent: 80, charging: true))
  }

  @Test func publishesOnlyWhenPowerChanges() async {
    let box = PowerBox()
    let source = HostStatusSource(hostName: "Example's Mac", power: { box.value.withLock { $0 } })
    await source.poll()
    let subscription = await source.subscribe()
    #expect(subscription.current.hostName == "Example's Mac")
    #expect(subscription.current.power?.batteryPercent == 80)
    var iterator = subscription.stream.makeAsyncIterator()
    await source.poll() // unchanged: nothing published
    box.value.withLock { $0 = HostPower(onACPower: false, batteryPercent: 79, charging: false) }
    await source.poll()
    let next = await iterator.next()
    #expect(next?.power == HostPower(onACPower: false, batteryPercent: 79, charging: false))
    await source.stop()
  }

  #if os(macOS)
    @Test func pmsetIsRunWithACapAndTimeout() async throws {
      let runner = FakeCommandRunner { request in
        request
          .executable == "/usr/bin/pmset" ?
          .ok("Now drawing from 'Battery Power'\n -InternalBattery-0 (id=1)\t55%; discharging;") : nil
      }
      let power = await HostStatusSource.readPower(runner: runner)
      #expect(power == HostPower(onACPower: false, batteryPercent: 55, charging: false))
      let request = try #require(runner.requests.first)
      #expect(request.arguments == ["-g", "batt"])
      #expect(request.maxOutputBytes <= 16 * 1024)
      #expect(request.timeout <= .seconds(5))
    }
  #endif

  /// A connected client gets the host status after the snapshot (and the earnings, when on).
  @Test func clientReceivesHostStatusAfterTheSnapshot() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    guard case .snapshot = try await client.receive() else {
      Issue.record("expected the snapshot first")
      return
    }
    guard case let .hostStatus(status) = try await client.receive() else {
      Issue.record("expected the host status right after the snapshot")
      return
    }
    #expect(status.hostName == "test-mac")
  }
}
