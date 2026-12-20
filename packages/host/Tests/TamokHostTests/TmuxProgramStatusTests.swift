import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

/// OSC 7501 from tmux panes (TAM-37). tmux drops 7501 from `capture-pane -e` but passes the pane's raw bytes
/// to control-mode clients as `%output` (verified against tmux 3.8,
/// docs/versions/2026-11-28-osc7501-program-status.md).
@Suite(.timeLimit(.minutes(5)))
struct TmuxControlStreamTests {
  @Test func decodesRecordedControlModeOutputIntoPaneRecords() throws {
    var stream = TmuxControlStream()
    let data = try Fixture.data("real/tmux/control-mode-codex.txt")
    let reports = stream.feed(data, at: Date(timeIntervalSince1970: 0))
    #expect(reports["%0"]?.compactMap(\.report).map(\.state) == [.idle, .working, .done])
    #expect(stream.summary(pane: "%0")?.state == .idle)
    #expect(stream.summary(pane: "%0")?.app == "codex")
    #expect(stream.summary(pane: "%1") == nil)
  }

  @Test func unescapesOctalAndKeepsUTF8() {
    let line = #"%output %3 caf\303\251 \134 é \033]7501;state=working\007"#
    #expect(TmuxControlStream.decodeOutput(line[...]) == TmuxControlStream.Output(
      pane: "%3", bytes: Array("café \\ é \u{1B}]7501;state=working\u{07}".utf8)
    ))
    let extended = #"%extended-output %4 120 : \033]7501;state=done\033\134"#
    #expect(TmuxControlStream.decodeOutput(extended[...])?.pane == "%4")
    #expect(TmuxControlStream.decodeOutput("%begin 1 2 0") == nil)
    #expect(TmuxControlStream.decodeOutput("%output %x hi") == nil)
  }

  @Test func joinsLinesAndSequencesSplitAcrossReads() {
    let text = "%output %0 \\033]7501;state=wor\n%output %0 king:app=codex\\033\\134\n"
    let bytes = Array(text.utf8)
    for cut in [1, 15, 30, 40, bytes.count - 1] {
      var stream = TmuxControlStream()
      _ = stream.feed(Data(bytes[..<cut]), at: Date())
      _ = stream.feed(Data(bytes[cut...]), at: Date())
      #expect(stream.summary(pane: "%0")?.state == .working, "cut at \(cut)")
    }
  }

  @Test func dropsOverlongLinesWithoutBufferingThem() {
    var stream = TmuxControlStream()
    let long = "%output %0 " + String(repeating: "A", count: TmuxControlStream.maxLineBytes + 10)
    _ = stream.feed(Data(long.utf8), at: Date())
    #expect(stream.bufferedBytes <= TmuxControlStream.maxLineBytes)
    _ = stream.feed(Data("\n%output %0 \\033]7501;state=blocked:kind=question\\007\n".utf8), at: Date())
    #expect(stream.summary(pane: "%0")?.state == .needsYou(reason: .question))
  }

  @Test func capsTheNumberOfPanes() {
    var stream = TmuxControlStream()
    var text = ""
    for pane in 0 ..< (TmuxControlStream.maxPanes + 20) {
      text += "%output %\(pane) \\033]7501;state=working\\007\n"
    }
    _ = stream.feed(Data(text.utf8), at: Date())
    #expect(stream.paneCount == TmuxControlStream.maxPanes)
  }
}

@Suite(.timeLimit(.minutes(5)))
struct TmuxControlFollowerTests {
  @Test func attachesOneIgnoreSizeControlClientPerSessionAndNeverWritesToIt() async throws {
    let launcher = FakeControlLauncher()
    let follower = TmuxControlFollower(tmuxPath: "/fake/tmux", launcher: launcher)
    let target = TmuxFollowTarget(socket: "/tmp/tmux-501/default", session: "work")
    await follower.follow([target])
    await follower.follow([target])
    #expect(launcher.launches == [[
      "-S", "/tmp/tmux-501/default", "-C", "attach-session", "-t", "=work", "-f", "ignore-size",
    ]])
    launcher.emit(0, "%output %1 \\033]7501;state=working:app=codex\\033\\134\n")
    try await eventually {
      await follower.summary(socket: target.socket, pane: "%1")?.state == .working
    }
    #expect(launcher.writes == 0)
  }

  @Test func stopsClientsForSessionsThatAreGoneAndRestartsOnesThatExited() async throws {
    let launcher = FakeControlLauncher()
    let follower = TmuxControlFollower(tmuxPath: "/fake/tmux", launcher: launcher, restartDelay: .zero)
    let work = TmuxFollowTarget(socket: "/s", session: "work")
    let other = TmuxFollowTarget(socket: "/s", session: "other")
    await follower.follow([work, other])
    #expect(launcher.launches.count == 2)
    await follower.follow([work])
    #expect(launcher.terminated.count == 1)
    // The client for "work" exits (the session was killed and made again): the next follow starts a new one.
    let workIndex = try #require(launcher.launches.firstIndex { $0.contains("=work") })
    launcher.exit(workIndex)
    try await eventually { await follower.runningCount == 0 }
    await follower.follow([work])
    #expect(launcher.launches.count == 3)
    await follower.stop()
    #expect(await follower.runningCount == 0)
  }
}

@Suite(.timeLimit(.minutes(5)))
struct TmuxSourceProgramStatusTests {
  @Test func aPanesProgramStatusOutranksTheStateFileAndTheFollowerSeesEverySession() async throws {
    let home = try AgentHome.make()
    defer { home.cleanup() }
    let list = try Fixture.text("real/tmux/list-panes.txt")
    let runner = FakeCommandRunner { request in
      if request.executable == TmuxConformance.tmux {
        return TmuxConformance.verb(request) == "list-panes" ? .ok(list) : .ok("")
      }
      if request.executable == "/bin/ps", request.arguments.first == "-axo" {
        return .ok(TmuxConformance.processes)
      }
      return home.respondCommon(request)
    }
    let changed = Date(timeIntervalSince1970: 2_000_000_000)
    let feed = FakeProgramStatusFeed(summaries: [
      "%1": ProgramStatusSummary(
        state: .needsYou(reason: .permission),
        activity: "approve shell",
        app: "codex",
        changedAt: changed
      ),
      // The shell pane has no agent: a record there (left by some other program) is not an agent's status.
      "%2": ProgramStatusSummary(state: .working, activity: nil, app: nil, changedAt: changed),
    ])
    let source = TmuxSource(
      configuration: .init(
        tmuxPath: TmuxConformance.tmux, sockets: { [TmuxConformance.socket] }, enterDelay: .milliseconds(1),
        programStatus: feed
      ),
      runner: runner, claude: home.claude(runner: runner), codex: home.codex(),
      worktrees: WorktreeResolver(runner: runner)
    )
    let sessions = try await source.discover()
    let codex = try #require(sessions.first { $0.id == "tmux:default:%1" })
    #expect(codex.state == .needsYou(reason: .permission))
    #expect(codex.statusSource == .programStatus)
    #expect(codex.updatedAt >= changed)
    #expect(codex.inboxRow?.activityLine == "approve shell")
    let shell = try #require(sessions.first { $0.id == "tmux:default:%2" })
    #expect(shell.statusSource == .heuristic && shell.state == .idle)
    let claude = try #require(sessions.first { $0.id == "tmux:default:%0" })
    #expect(claude.statusSource != .programStatus)
    let sessionsFollowed = await feed.followed
    // Only sessions with an agent pane get a control client ("scratch" holds only a shell).
    #expect(sessionsFollowed == [TmuxFollowTarget(socket: TmuxConformance.socket, session: "work")])
  }
}

/// Status ranking (docs/ARCHITECTURE.md, status model): hooks, then OSC 7501, then state files and screens.
@Suite(.timeLimit(.minutes(5)))
struct ProgramStatusRankingTests {
  let changed = Date(timeIntervalSince1970: 1_900_000_000)

  func summary(_ state: SessionState, source: StatusSource, at: Date) -> SessionSummary {
    SessionSummary(
      id: "s", title: "t", agent: "codex", source: "tmux", cwd: nil, state: state, statusSource: source,
      updatedAt: at, capabilities: [.readScreen]
    )
  }

  @Test func programStatusOutranksAStateFileEvenWhenTheFileIsNewer() {
    var session = summary(.working, source: .stateFile, at: changed.addingTimeInterval(60))
    session.applyProgramStatus(ProgramStatusSummary(state: .idle, activity: nil, app: "codex", changedAt: changed))
    #expect(session.state == .idle && session.statusSource == .programStatus)
    #expect(session.updatedAt == changed)
  }

  @Test func programStatusReplacesAScreenDialogUnlessItAlsoSaysTheAgentWaits() {
    let dialog = PermissionRequest(
      id: "d1", kind: .question, tool: ScreenDialog.toolName, summary: "Pick", detail: "", choices: ["a", "b"],
      askedAt: changed
    )
    var waiting = summary(.needsYou(reason: .question), source: .heuristic, at: changed)
    waiting.pendingPermission = dialog
    waiting.capabilities.insert(.answerPermission)
    var stillWaiting = waiting
    stillWaiting.applyProgramStatus(ProgramStatusSummary(
      state: .needsYou(reason: .permission), activity: nil, app: nil, changedAt: changed
    ))
    // The record says someone must act; the parsed dialog is how to answer, so it stays.
    #expect(stillWaiting.pendingPermission == dialog && stillWaiting.capabilities.contains(.answerPermission))
    #expect(stillWaiting.statusSource == .programStatus)
    waiting.applyProgramStatus(ProgramStatusSummary(state: .working, activity: nil, app: nil, changedAt: changed))
    #expect(waiting.pendingPermission == nil && !waiting.capabilities.contains(.answerPermission))
    #expect(waiting.state == .working)
  }

  @Test func aHookAtOrAfterTheReportWinsAnOlderHookDoesNot() async {
    let source = FixtureSource(id: "fixture")
    var session = summary(.working, source: .stateFile, at: changed.addingTimeInterval(60))
    session.id = "agent-1"
    session.applyProgramStatus(ProgramStatusSummary(state: .working, activity: nil, app: nil, changedAt: changed))
    await source.add(session)
    let registry = SessionRegistry(refreshInterval: .seconds(60), now: { changed.addingTimeInterval(1) })
    await registry.register(source)
    await registry.start()
    defer { Task { await registry.stop() } }

    await registry.record(HookSignal(agentSessionID: "agent-1", state: .idle, at: changed.addingTimeInterval(-5)))
    #expect(await registry.session("fixture:agent-1")?.statusSource == .programStatus)
    #expect(await registry.session("fixture:agent-1")?.state == .working)

    await registry.record(HookSignal(agentSessionID: "agent-1", state: .needsYou(reason: .permission), at: changed))
    #expect(await registry.session("fixture:agent-1")?.statusSource == .hook)
    #expect(await registry.session("fixture:agent-1")?.state == .needsYou(reason: .permission))
  }
}

// MARK: - Fakes

actor FakeProgramStatusFeed: ProgramStatusFeed {
  let summaries: [String: ProgramStatusSummary]
  private(set) var followed: [TmuxFollowTarget] = []

  init(summaries: [String: ProgramStatusSummary]) {
    self.summaries = summaries
  }

  func follow(_ targets: [TmuxFollowTarget]) {
    followed = targets
  }

  func summary(socket _: String, pane: String) -> ProgramStatusSummary? {
    summaries[pane]
  }
}

/// Records launches and lets a test push output into or end each fake control client.
final class FakeControlLauncher: ControlClientLauncher, Sendable {
  private struct State {
    var launches: [[String]] = []
    var outputs: [@Sendable (Data) -> Void] = []
    var exits: [@Sendable () -> Void] = []
    var terminated: [Int] = []
    var writes = 0
  }

  private let state = Mutex(State())

  var launches: [[String]] {
    state.withLock { $0.launches }
  }

  var terminated: [Int] {
    state.withLock { $0.terminated }
  }

  var writes: Int {
    state.withLock { $0.writes }
  }

  func launch(
    executable _: String,
    arguments: [String],
    onOutput: @escaping @Sendable (Data) -> Void,
    onExit: @escaping @Sendable () -> Void
  ) throws -> any ControlClientHandle {
    let index = state.withLock { state in
      state.launches.append(arguments)
      state.outputs.append(onOutput)
      state.exits.append(onExit)
      return state.launches.count - 1
    }
    return FakeHandle { [weak self] in
      self?.state.withLock { $0.terminated.append(index) }
    }
  }

  func emit(_ index: Int, _ text: String) {
    let output = state.withLock { $0.outputs[index] }
    output(Data(text.utf8))
  }

  func exit(_ index: Int) {
    let exit = state.withLock { $0.exits[index] }
    exit()
  }

  struct FakeHandle: ControlClientHandle {
    let onTerminate: @Sendable () -> Void

    func terminate() {
      onTerminate()
    }
  }
}
