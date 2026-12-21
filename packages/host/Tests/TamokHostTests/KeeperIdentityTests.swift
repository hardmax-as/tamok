import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// What runs inside a keeper session, found by the host's process scan (TAM-144), and what the phone gets from it.
@Suite(.timeLimit(.minutes(5)))
struct KeeperIdentityTests {
  @Test func keeperRowCarriesWhatRunsUnderItsKeeper() async throws {
    let keeper = try await OneKeeper()
    defer { keeper.close() }
    let row = try #require(await keeper.source.discover().first)
    #expect(row.agent == "claude" && row.agentSessionID == AgentHome.sessionID)
    #expect(row.cwd == AgentHome.claudeCwd && row.branch == "agent-1")
    // The keeper's program status stays the state; the scan adds the transcript next to its screen.
    #expect(row.state == .working && row.statusSource == .programStatus)
    #expect(row.capabilities == [.readScreen, .readTranscript])
    #expect(try await !keeper.source.transcript(sessionID: row.id, limit: 5).isEmpty)
    // Model and subagents are what the Claude reader reports for that session, as on a zmx row.
    let claude = try #require(await keeper.home.enricherStates().claude)
    let reported = SessionSummary(
      id: "", title: "", agent: "claude", source: "", cwd: nil, state: .idle, statusSource: .heuristic,
      updatedAt: Date(), preview: nil
    ).withModel(claude.model).withSubagents(claude.subagents)
    #expect(row.model == reported.model && row.subagents == reported.subagents)
  }

  /// Rows reuse a process scan for two seconds. A message's recipient is checked against what runs there now.
  @Test func aMessageIsCheckedAgainstTheConversationRunningNow() async throws {
    let keeper = try await OneKeeper()
    defer { keeper.close() }
    let registry = SessionRegistry()
    await registry.register(keeper.source)
    await registry.refreshAll()
    let recipient = try TextRecipient(#require(await registry.session("keeper:build")))
    #expect(recipient.agentSessionID == AgentHome.sessionID)
    let state = keeper.home.claudeDirectory.appending(path: "sessions/\(AgentHome.claudePid).json")
    let next = try String(contentsOf: state, encoding: .utf8)
      .replacingOccurrences(of: AgentHome.sessionID, with: "99999999-2222-4333-8444-555555555555")
    try next.write(to: state, atomically: true, encoding: .utf8)
    await registry.refreshAll()
    #expect(await registry.session("keeper:build")?.agentSessionID == AgentHome.sessionID, "the row is a moment old")
    var typed = false
    await #expect(throws: TextRecipient.replaced) {
      try await registry.whileOpen(recipient, in: "keeper:build") { typed = true }
    }
    #expect(!typed)
  }

  /// A keeper's directory name and its app label are the user's to choose; only the native id the host found in
  /// the process tree under the keeper identifies the agent there.
  @Test func hooksReachAKeeperRowOnlyThroughTheNativeIDTheScanFound() async {
    var row = SessionSummary(
      id: "keeper:build", title: "Build", agent: "claude", source: KeeperSource.sourceID, cwd: "/repo",
      state: .working, statusSource: .programStatus, updatedAt: Date(), preview: nil
    )
    row.agentSessionID = "native"
    let registry = SessionRegistry()
    let rows = [row.id: row]
    #expect(await registry.match(agent: .claude, agentSessionID: "native", zmxSession: nil, cwd: nil, in: rows)
      == row.id)
    #expect(await registry.match(agent: .claude, agentSessionID: "other", zmxSession: "build", cwd: "/repo", in: rows)
      == nil)
    #expect(await registry.match(agent: .codex, agentSessionID: "native", zmxSession: nil, cwd: nil, in: rows) == nil)
  }

  /// A held prompt from the agent in a keeper is answered on the keeper's row, not on a separate hook-only row.
  @Test func heldPermissionLandsOnTheKeeperRow() async throws {
    let keeper = try await OneKeeper()
    defer { keeper.close() }
    let broker = PermissionBroker(timeout: .seconds(30))
    let registry = SessionRegistry(broker: broker, refreshInterval: .seconds(60), startSeq: 1000)
    await registry.register(keeper.source)
    await registry.start()
    defer { Task { await registry.stop() } }
    let text = try #require(String(bytes: hookFixture("permission-request-bash"), encoding: .utf8))
      .replacingOccurrences(of: "abc123", with: AgentHome.sessionID)
    let hook = try ClaudePermissionHook.parse(Data(text.utf8))
    let held = Task { await broker.hold(hook, zmxSession: nil) }
    try await eventually(timeout: .seconds(30)) { await registry.session("keeper:build")?.pendingPermission != nil }
    let row = try #require(await registry.session("keeper:build"))
    #expect(row.capabilities.contains(.answerPermission) && row.state == .needsYou(reason: .permission))
    #expect(await registry.session("hook:" + AgentHome.sessionID) == nil)
    let permission = try #require(row.pendingPermission)
    guard case .broker = await registry.permissionOwner(sessionID: row.id, permissionID: permission.id) else {
      Issue.record("the keeper row's prompt is not the broker's")
      return
    }
    await broker.shutdown()
    _ = await held.value
  }

  @Test func idlePlainShellKeeperMapsToShellAgentFolderTitleAndIdleState() {
    let raw = SessionSummary(
      id: "r-ec36a2f6c3",
      title: "r-ec36a2f6c3",
      agent: "terminal",
      source: KeeperSource.sourceID,
      cwd: nil,
      state: .unknown,
      statusSource: .programStatus,
      updatedAt: Date(),
      preview: nil
    )
    let enriched = raw.withIdentity(KeeperIdentity.Found(
      terminalPID: 4242,
      isPlainShell: true,
      cwd: "/Users/example/development/tamok",
      repoRoot: "/Users/example/development/tamok",
      branch: "main"
    ))
    #expect(enriched.agent == "shell")
    #expect(enriched.title == "tamok")
    #expect(enriched.state == .idle)
    #expect(enriched.statusSource == .heuristic)
    #expect(enriched.branch == "main")

    // An explicit program-status title or non-shell process keeps its own agent/state untouched.
    let explicit = SessionSummary(
      id: "r-1234567890",
      title: "Build Watcher",
      agent: "fixture",
      source: KeeperSource.sourceID,
      cwd: nil,
      state: .working,
      statusSource: .programStatus,
      updatedAt: Date(),
      preview: nil
    ).withIdentity(KeeperIdentity.Found(terminalPID: 4243, isPlainShell: true, cwd: "/Users/example/repo"))
    #expect(explicit.agent == "fixture")
    #expect(explicit.title == "Build Watcher")
    #expect(explicit.state == .working)
  }

  /// Two live keeper tabs resuming the same native session ID must never spawn a third synthetic `hook:` duplicate
  /// card on non-permission tool/status hooks. When exactly one tab is active, the activity line attaches to it.
  @Test func duplicateKeepersWithSharedNativeIDNeverSpawnSyntheticHookRow() async {
    let sharedID = "11111111-2222-3333-4444-555555555555"
    let now = Date()
    let activeKeeper = SessionSummary(
      id: "r-active", title: "Release Notes", agent: "claude", agentSessionID: sharedID,
      source: KeeperSource.sourceID, cwd: "/Users/example/docs", state: .working, statusSource: .programStatus,
      updatedAt: now
    )
    let idleKeeper = SessionSummary(
      id: "r-idle", title: "Release Notes", agent: "claude", agentSessionID: sharedID,
      source: KeeperSource.sourceID, cwd: "/Users/example/docs", state: .idle, statusSource: .programStatus,
      updatedAt: now.addingTimeInterval(-60)
    )
    let source = FixtureSource(id: KeeperSource.sourceID, sessions: [activeKeeper, idleKeeper])
    let registry = SessionRegistry(refreshInterval: .seconds(60))
    await registry.register(source)
    await registry.refreshAll()

    await registry.record(HookSignal(
      agentSessionID: sharedID, agent: .claude, cwd: "/Users/example/docs",
      state: .working, at: now.addingTimeInterval(5), activity: .set("browser · batch")
    ))
    #expect(await registry.session("hook:\(sharedID)") == nil)
    #expect(await registry.session("keeper:r-active")?.inboxRow?.activityLine == "browser · batch")
    #expect(await registry.session("keeper:r-idle")?.state == .idle)

    // When both live keepers are active, skip guessing without creating a third synthetic hook row.
    var bothActive = idleKeeper
    bothActive.state = .working
    await source.add(bothActive)
    await registry.refreshAll()
    #expect(await registry.session("hook:\(sharedID)") == nil)
  }
}

/// One keeper session, served by this test process, running the shared `AgentHome` Claude session.
private struct OneKeeper {
  let root: URL
  let home: AgentHome
  let source: KeeperSource
  let listener: FileHandle
  let watch: FileHandle
  let follower: Task<Void, Never>

  init() async throws {
    root = try keeperScratch()
    home = try AgentHome.make()
    let directory = root.appending(path: "build")
    try SecureFile.ensureDirectory(directory)
    listener = try keeperListener(directory.appending(path: "keeper.v1"))
    let source = KeeperSource(path: root.path, identity: KeeperConformance.identity(home))
    self.source = source
    _ = await source.discover()
    watch = try acceptKeeperTestPeer(listener)
    try watch.write(contentsOf: Data("screen-v1\nworking\t\t\tclaude\tBuild\tCompiling\n".utf8))
    follower = Task { for await _ in source.changes() {} }
    try await eventually(timeout: .seconds(30)) { await source.discover().first?.agentSessionID == AgentHome.sessionID }
  }

  func close() {
    follower.cancel()
    try? watch.close()
    try? listener.close()
    try? FileManager.default.removeItem(at: root)
    home.cleanup()
  }
}
