import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct PlainTerminalParserTests {
  @Test func parsesPidParentTerminalAndCommand() {
    let processes = PlainTerminalParsers.processes("""
      501   500 ttys001  /usr/bin/login -flp example /bin/zsh
    30001   502 ttys001  claude --model opus
    30005     1 ??       claude -p summarise
    garbage
    """)
    #expect(processes.map(\.pid) == [501, 30001, 30005])
    #expect(processes[1].tty == "ttys001" && processes[1].command == "claude --model opus")
    #expect(processes[2].tty == nil)
  }

  @Test func knowsWhichProcessesAreMultiplexers() {
    #expect(PlainTerminalParsers.isMultiplexer("/Applications/supacode.app/Contents/Resources/zmx/zmx attach x"))
    #expect(PlainTerminalParsers.isMultiplexer("tmux new -s work"))
    #expect(PlainTerminalParsers.isMultiplexer("/opt/homebrew/bin/herdr server"))
    // Terminal emulators are not multiplexers: their agents are hook-only sessions.
    #expect(!PlainTerminalParsers.isMultiplexer("/Applications/Ghostty.app/Contents/MacOS/ghostty"))
    #expect(!PlainTerminalParsers.isMultiplexer("/usr/bin/login -flp example /bin/zsh"))
  }

  /// Zellij and WezTerm always expose their panes (a socket per server or GUI), so an agent below them is
  /// theirs. kitty and cmux expose theirs only when the user opted in, so an agent below them stays a hook-only
  /// session unless their adapter is active (TAM-51).
  @Test func terminalAdaptersClaimTheirAgentsOnlyWhileActive() {
    #expect(PlainTerminalParsers.isMultiplexer("/opt/homebrew/bin/zellij --server /var/folders/x/T/zellij-501/c/s"))
    #expect(PlainTerminalParsers.isMultiplexer("/opt/homebrew/bin/wezterm-mux-server --daemonize"))
    #expect(PlainTerminalParsers.isMultiplexer("/Applications/WezTerm.app/Contents/MacOS/wezterm-gui"))
    let processes = PlainTerminalParsers.processes("""
    10000     1 ??       /Applications/kitty.app/Contents/MacOS/kitty
    30001 10000 ttys001  claude
    11000     1 ??       /Applications/cmux.app/Contents/MacOS/cmux
    30003 11000 ttys002  claude
    """)
    #expect(PlainTerminalSource.candidates(processes)[.claude] == [30001, 30003])
    #expect(PlainTerminalSource.candidates(processes, claimed: ["kitty"])[.claude] == [30003])
    #expect(PlainTerminalSource.candidates(processes, claimed: ["kitty", "cmux"])[.claude] == nil)
  }

  @Test func extractsExecutableFromBundledAppPathsWithSpaces() {
    let bundledKeeper = "/Users/example/Applications/Tamok Workspace.app/Contents/Helpers/TamokHost.app"
      + "/Contents/MacOS/tamok-keeper --managed-shell /bin/zsh /Users/example/repo"
    #expect(AgentProcessFinder.executable(of: bundledKeeper) == "tamok-keeper")
    #expect(
      AgentProcessFinder.executable(
        of: "/Applications/Sample App.app/Contents/Resources/zmx/zmx attach work"
      ) == "zmx"
    )
    // Arguments pointing at an app bundle must never replace the real binary name.
    #expect(
      AgentProcessFinder.executable(
        of: "/usr/bin/python3 /Applications/My App.app/Contents/MacOS/tamok-keeper"
      ) == "python3"
    )
    #expect(
      AgentProcessFinder.executable(
        of: "/Users/example/.local/bin/helper dir/My App.app/Contents/MacOS/claude"
      ) == "helper"
    )
    #expect(
      AgentProcessFinder.executable(
        of: "/bin/echo Sample.app/Contents/MacOS/claude"
      ) == "echo"
    )
    #expect(AgentProcessFinder.executable(of: "echo Sample.app/Contents/MacOS/claude") == "echo")
  }

  @Test func bundledKeeperInAppPathWithSpacesClaimsChildAgents() {
    let keeper = "/Users/example/Applications/Tamok Workspace.app/Contents/Helpers/TamokHost.app"
      + "/Contents/MacOS/tamok-keeper --managed-shell /bin/zsh"
    let processes = PlainTerminalParsers.processes("""
    23231     1 ??       \(keeper) /Users/example/repo
    23232 23231 ttys005  -zsh
    23361 23232 ttys005  agy --conversation=abc
    76304     1 ??       \(keeper) /Users/example/docs
    76326 76304 ttys007  /Users/example/.local/bin/claude --resume 11111111-1111-1111-1111-111111111111
    80000     1 ??       /Applications/Ghostty.app/Contents/MacOS/ghostty
    80001 80000 ttys010  claude
    """)
    let unclaimed = PlainTerminalSource.candidates(processes)
    #expect(unclaimed[.gemini] == [23361])
    #expect(unclaimed[.claude] == [76326, 80001])

    let claimed = PlainTerminalSource.candidates(processes, claimed: ["tamok-keeper"])
    #expect(claimed[.gemini] == nil)
    #expect(claimed[.claude] == [80001])
  }

  @Test func skipsHeadlessCodexCommands() {
    #expect(PlainTerminalParsers.isInteractiveCodex("codex"))
    #expect(PlainTerminalParsers.isInteractiveCodex("codex --model gpt-5 resume"))
    #expect(!PlainTerminalParsers.isInteractiveCodex("codex exec fix it"))
    #expect(!PlainTerminalParsers.isInteractiveCodex("/opt/homebrew/bin/codex app-server"))
  }
}

/// Hook-only sessions: found without any multiplexer, matched to hooks, never typed into.
@Suite(.timeLimit(.minutes(5)))
struct PlainTerminalSourceTests {
  @Test func listsOnlyInteractiveAgentsOutsideMultiplexers() async throws {
    let (world, runner) = try await PlainTerminalConformance.runningWithRunner()
    defer { world.cleanup() }
    let sessions = try await world.source.discover()
    #expect(Set(sessions.map(\.id)) == [AgentHome.sessionID, AgentHome.threadID])
    let claude = try #require(sessions.first { $0.agent == "claude" })
    #expect(claude.cwd == AgentHome.claudeCwd)
    #expect(claude.repoRoot == "/Users/example/claude-repo")
    #expect(claude.capabilities == [.readTranscript])
    // Only reads: one process snapshot, cwds, start times, git, the Claude list.
    let tools = Set(runner.requests.map { ($0.executable as NSString).lastPathComponent })
    #expect(tools.isSubset(of: ["ps", "lsof", "git", "claude"]))
  }

  @Test func writesAreRefusedWithAClearMessageAndNothingRuns() async throws {
    let (world, runner) = try await PlainTerminalConformance.runningWithRunner()
    defer { world.cleanup() }
    _ = try await world.source.discover()
    let before = runner.requests.count
    await #expect(throws: SourceError.readOnly(PlainTerminalSource.writeRefusal)) {
      try await world.source.send(text: "hi", sessionID: AgentHome.sessionID)
    }
    await #expect(throws: SourceError.readOnly(PlainTerminalSource.writeRefusal)) {
      try await world.source.send(key: .escape, sessionID: AgentHome.sessionID)
    }
    await #expect(throws: SourceError.readOnly(PlainTerminalSource.writeRefusal)) {
      try await world.source.paste(text: "hi", sessionID: AgentHome.threadID)
    }
    #expect(runner.requests.count == before)
    #expect(world.source.writeRefusal == PlainTerminalSource.writeRefusal)
  }

  @Test func theRegistryRefusesWritesWithTheSourcesMessageAndMatchesHooks() async throws {
    let (world, _) = try await PlainTerminalConformance.runningWithRunner()
    defer { world.cleanup() }
    let registry = SessionRegistry(refreshInterval: .seconds(60))
    await registry.register(world.source)
    await registry.refreshAll()
    let id = "terminal:\(AgentHome.sessionID)"
    #expect(await registry.session(id) != nil)
    await #expect(throws: SourceError.readOnly(PlainTerminalSource.writeRefusal)) {
      try await registry.send(text: "hi", sessionID: id)
    }
    await #expect(throws: SourceError.readOnly(PlainTerminalSource.writeRefusal)) {
      try await registry.send(key: .enter, sessionID: id)
    }
    await #expect(throws: SourceError.readOnly(PlainTerminalSource.writeRefusal)) {
      try await registry.paste(text: "hi", sessionID: id)
    }
    // The phone gets the reason, not a generic "not supported".
    let wire = ClientConnection.wireError(SourceError.readOnly(PlainTerminalSource.writeRefusal))
    #expect(wire == WireError(code: .notSupported, message: PlainTerminalSource.writeRefusal))
    // A Claude hook for this session lands on the hook-only row, not on a synthetic one.
    await registry.record(HookSignal(
      agentSessionID: AgentHome.sessionID, state: .needsYou(reason: .permission), at: Date().addingTimeInterval(60)
    ))
    #expect(await registry.session(id)?.state == .needsYou(reason: .permission))
    #expect(await registry.session(id)?.statusSource == .hook)
    #expect(await registry.sessions.count { $0.source == SessionRegistry.hookSourceID } == 0)
  }

  @Test func registryDropsReadOnlyTerminalDuplicateOwnedByKeeperAndRoutesHooks() async {
    let registry = SessionRegistry(refreshInterval: .seconds(60))
    let sharedID = "11111111-2222-3333-4444-555555555555"
    let plainOnlyID = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
    let now = Date()
    let keeperRow = SessionSummary(
      id: "keeper:r-demo1234", title: "Managed session", agent: "claude", agentSessionID: sharedID,
      source: "keeper", cwd: "/Users/example/sample-repo", state: .working, statusSource: .programStatus,
      updatedAt: now, capabilities: [.readTranscript, .readScreen, .sendText, .sendKeys]
    )
    let terminalDuplicate = SessionSummary(
      id: "terminal:\(sharedID)", title: "Managed session", agent: "claude", agentSessionID: sharedID,
      source: "terminal", cwd: "/Users/example/sample-repo", state: .working, statusSource: .heuristic,
      updatedAt: now, capabilities: [.readTranscript]
    )
    let terminalUnique = SessionSummary(
      id: "terminal:\(plainOnlyID)", title: "Ghostty session", agent: "claude", agentSessionID: plainOnlyID,
      source: "terminal", cwd: "/Users/example/other-repo", state: .idle, statusSource: .heuristic,
      updatedAt: now, capabilities: [.readTranscript]
    )
    var rows = [keeperRow.id: keeperRow, terminalDuplicate.id: terminalDuplicate, terminalUnique.id: terminalUnique]
    await registry.reconcilePlainTerminals(in: &rows)
    #expect(rows[keeperRow.id] != nil)
    #expect(rows[terminalDuplicate.id] == nil)
    #expect(rows[terminalUnique.id] != nil)

    // With the duplicate dropped, a held permission hook matches the writable keeper row unambiguously.
    let matched = await registry.match(
      agent: .claude, agentSessionID: sharedID, zmxSession: nil,
      cwd: "/Users/example/sample-repo", heldPermission: true, in: rows
    )
    #expect(matched == keeperRow.id)
  }
}
