import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct ResumeInventoryTests {
  @Test(arguments: [false, true])
  func resumeNeedsACompleteScanOfTheOtherSource(truncated: Bool) async throws {
    let conversation = UUID().uuidString
    let world = try await StartWorld.make(conversations: [
      RecentConversation(id: conversation, agent: .claude, title: "Earlier work", updatedAt: .now),
    ])
    defer { world.cleanup() }
    let readable = Mutex(false)
    let runner = FakeCommandRunner { _ in
      if readable.withLock({ $0 }) {
        return .ok("")
      }
      return truncated ? CommandResult(status: 0, stdout: Data(), truncated: true) : nil
    }
    let (claude, codex) = RealTerminal.emptyEnrichers(dir: "/missing", runner: runner)
    let other = TmuxSource(
      configuration: .init(tmuxPath: "/tmux", sockets: { ["/tmp/other"] }),
      runner: runner,
      claude: claude,
      codex: codex,
      worktrees: WorktreeResolver(runner: runner)
    )
    let registry = await world.service.registry
    await registry.register(other)
    func resume(_ id: String) async -> StartSessionResult {
      await world.service.start(world.request, requestId: id, deviceId: world.device, conversationId: conversation)
    }
    #expect(await resume("unscanned").error?.message.contains("Can't verify") == true)
    await registry.refreshAll()
    #expect(await resume("partial").error?.message.contains("Can't verify") == true)
    #expect(await registry.resumeClaims.isEmpty)
    readable.withLock { $0 = true }
    await registry.refreshAll()
    #expect(await resume("complete").sessionId != nil)
  }

  @Test func losingTheIdentifyingSourceInvalidatesAnOlderEmptyProcessCensus() async throws {
    let registry = SessionRegistry()
    let runner = FakeCommandRunner { _ in .ok("1 0 ?? launchd") }
    let (claude, codex) = RealTerminal.emptyEnrichers(dir: "/missing", runner: runner)
    let emptyCensus = PlainTerminalSource(
      runner: runner,
      claude: claude,
      codex: codex,
      worktrees: WorktreeResolver(runner: runner)
    )
    let conversation = UUID()
    var live = SessionSummary(
      id: "pane",
      title: "work",
      agent: "claude",
      source: "tmux",
      cwd: "/work",
      state: .working,
      statusSource: .hook,
      updatedAt: .now
    )
    live.agentSessionID = conversation.uuidString
    let tmux = FixtureSource(id: "tmux", sessions: [live])
    await registry.register(emptyCensus)
    await registry.register(tmux)
    await registry.refreshAll()
    let key = try #require(ResumeConversation(agent: .claude, id: conversation.uuidString))
    await registry.remove(sourceID: tmux.id)
    let refusal = WireError(
      code: .refused,
      message: "Can't verify running conversations. Try again after the next scan."
    )
    await #expect(throws: refusal) { try await registry.checkResumeAvailability(key) }
    await registry.refresh(sourceID: emptyCensus.id)
    try await registry.checkResumeAvailability(key)
  }

  @Test func unidentifiedLiveAgentCannotEstablishTheConversationIsAbsent() async throws {
    let conversation = UUID().uuidString
    let world = try await StartWorld.make(conversations: [
      RecentConversation(id: conversation, agent: .claude, title: "Earlier work", updatedAt: .now),
    ])
    defer { world.cleanup() }
    await world.source.add(SessionSummary(
      id: "unidentified", title: "Terminal", agent: "claude", source: world.source.id,
      cwd: world.request.place.path, state: .working, statusSource: .heuristic, updatedAt: .now
    ))
    await world.service.registry.refreshAll()
    let reply = await world.service.start(
      world.request, requestId: "unknown", deviceId: world.device, conversationId: conversation
    )
    #expect(reply.error?.message.contains("Can't verify") == true)
  }

  @Test func aMissingMultiplexerMustAccountForItsLiveAgentBeforeAnotherConversationCanStart() async throws {
    let home = try AgentHome.make()
    defer { home.cleanup() }
    let runner = FakeCommandRunner { request in
      if request.executable == "/tmux" {
        return .ok("%1\t20001\twork\t0\t0\t0\t80\t24\t1\t/tmp\tshell\n")
      }
      if request.arguments.contains("pid=,ppid=,tty=,command=") {
        return .ok("20001 1 ?? tmux\n30001 20001 ttys001 claude")
      }
      if request.arguments.contains("pid=,ppid=,command=") {
        return .ok(TmuxConformance.processes)
      }
      return home.respondCommon(request) ?? .ok("")
    }
    let (unknown, codex) = RealTerminal.emptyEnrichers(dir: "/missing", runner: runner)
    let worktrees = WorktreeResolver(runner: runner)
    let plain = PlainTerminalSource(runner: runner, claude: unknown, codex: codex, worktrees: worktrees)
    let registry = SessionRegistry()
    await registry.register(plain)
    await registry.refreshAll()
    let other = try #require(ResumeConversation(agent: .claude, id: UUID().uuidString))
    await #expect(throws: WireError.self) { try await registry.checkResumeAvailability(other) }
    let tmux = TmuxSource(
      configuration: .init(tmuxPath: "/tmux", sockets: { ["/tmp/a"] }), runner: runner,
      claude: home.claude(runner: runner), codex: codex, worktrees: worktrees
    )
    await registry.register(tmux)
    await registry.refreshAll()
    try await registry.checkResumeAvailability(other)
    await registry.remove(sourceID: tmux.id)
    await #expect(throws: WireError.self) { try await registry.checkResumeAvailability(other) }
    await registry.refreshAll()
    await #expect(throws: WireError.self) { try await registry.checkResumeAvailability(other) }
  }

  @Test func liveAgentUnderAnUnlistedMultiplexerStillBlocksResume() async throws {
    let home = try AgentHome.make()
    defer { home.cleanup() }
    let runner = FakeCommandRunner { request in
      if request.executable == "/bin/ps", request.arguments.contains("pid=,ppid=,tty=,command=") {
        return .ok("20001 1 ?? tmux\n30001 20001 ttys001 claude")
      }
      return home.respondCommon(request)
    }
    let source = PlainTerminalSource(
      runner: runner,
      claude: home.claude(runner: runner),
      codex: home.codex(),
      worktrees: WorktreeResolver(runner: runner)
    )
    let registry = SessionRegistry()
    await registry.register(source)
    await registry.refreshAll()
    #expect(await registry.sessions.isEmpty, "Multiplexer panes do not belong in the plain-terminal inbox.")
    let conversation = try #require(ResumeConversation(agent: .claude, id: AgentHome.sessionID))
    await #expect(throws: WireError.self) { _ = try await registry.claimResume(conversation) }
  }
}
