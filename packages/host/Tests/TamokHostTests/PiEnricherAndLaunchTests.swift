import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct PiEnricherAndLaunchTests {
  @Test func processFinderRecognizesInteractivePiAndRejectsNonInteractiveCommands() {
    #expect(AgentProcessFinder.agent(of: "pi") == .pi)
    #expect(AgentProcessFinder.agent(of: "/opt/homebrew/bin/pi --model sonnet:high") == .pi)
    #expect(AgentProcessFinder.agent(of: "pi --session 2ce610f7-458d-4a55-bf0a-de85d0029fa5") == .pi)
    #expect(
      AgentProcessFinder
        .agent(of: "node /usr/local/lib/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js")
        == .pi
    )
    #expect(AgentProcessFinder.agent(of: "bun /Users/dev/.bun/bin/pi --thinking high") == .pi)
    #expect(AgentProcessFinder.agent(of: "pi -- --print") == .pi)

    // Non-interactive subcommands and flags are not interactive sessions.
    for command in [
      "pi install some-ext",
      "pi remove some-ext",
      "pi update pi",
      "pi auth status",
      "pi mcp list",
      "pi --help",
      "pi -v",
      "pi -p \"summarize\"",
      "pi --print \"summarize\"",
      "pi --mode rpc",
      "pi --mode=json",
      "pi --export session.jsonl out.html",
      "pi --list-models",
    ] {
      #expect(AgentProcessFinder.agent(of: command) == nil, "Expected nil for \(command)")
    }
  }

  @Test func commandFlagsExtractValidatedSessionModelAndThinking() {
    let flags = PiParsers.commandFlags(
      "pi --session 2ce610f7-458d-4a55-bf0a-de85d0029fa5 --model anthropic/sonnet --thinking=high -- --session ignored"
    )
    #expect(flags.sessionID == "2ce610f7-458d-4a55-bf0a-de85d0029fa5")
    #expect(flags.model == "anthropic/sonnet")
    #expect(flags.thinking == "high")

    let pathSession = PiParsers.commandFlags("pi --session /tmp/some-session.jsonl")
    #expect(pathSession.sessionID == nil)

    let dashSession = PiParsers.commandFlags("pi --session-id=--bad")
    #expect(dashSession.sessionID == nil)
  }

  @Test func enricherMatchesLivePidReportAndUniqueTranscript() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let status = try PiStatusFixture(temp)
    let body = try Fixture.data("synthetic/pi/hello.jsonl")
    let file = try temp.write("sessions/--work-feature--/hello.jsonl", body)
    let sessionDir = PiSessionDirectory(temp.url.appending(path: "sessions").path)

    let enricher = PiEnricher(
      statusDirectory: { status.directory },
      sessionDirectory: { sessionDir }
    )
    try status.publish("agent_start", prompt: "confirm")
    let livePID = getpid()

    let enriched = await enricher.enrich(processes: [
      PiProcess(pid: livePID, cwd: "/work/feature", command: "pi --model claude-sonnet --thinking high"),
      PiProcess(pid: 999_999, cwd: "/work/other", command: "pi --session fixture-session"),
    ])

    let live = try #require(enriched[livePID])
    #expect(live.agent == .pi)
    #expect(live.agentSessionID == "fixture-session")
    #expect(live.state == SessionState.needsYou(reason: .permission))
    #expect(live.statusSource == StatusSource.hook)
    #expect(live.transcriptPath == FileAccessPolicy.realPath(file.path))
    #expect(live.model == SessionModel(name: "claude-sonnet", effort: "high"))
    #expect(live.preview == "Green")

    let entries = try await enricher.transcript(path: #require(live.transcriptPath), limit: 5)
    #expect(entries.map(\.text) == ["Choose a color", "Tried blue", "Green"])

    // Fallback via --session flag works without a live extension report (status stays unknown).
    let flagOnly = try #require(enriched[999_999])
    #expect(flagOnly.agentSessionID == "fixture-session")
    #expect(flagOnly.state == SessionState.unknown)
    #expect(flagOnly.transcriptPath == FileAccessPolicy.realPath(file.path))

    // Duplicate files with the same session ID make the transcript ambiguous and nil.
    _ = try temp.write("sessions/copy.jsonl", body)
    let ambiguous = await enricher.enrich(processes: [
      PiProcess(pid: livePID, cwd: "/work/feature", command: "pi"),
    ])
    #expect(ambiguous[livePID]?.state == SessionState.needsYou(reason: .permission))
    #expect(ambiguous[livePID]?.transcriptPath == nil)

    try status.writer.close()
  }

  @Test func registryPreservesOsc7501ProgramStatusForPiTerminals() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let pi = PiSessionSource(directory: { .init(temp.url.path) })
    let oscPane = SessionSummary(
      id: "keeper:pi-pane",
      title: "Pi · tamok",
      agent: "pi",
      source: "keeper",
      cwd: "/work/tamok",
      state: .needsYou(reason: .permission),
      statusSource: .programStatus,
      updatedAt: Date(),
      capabilities: [.readScreen, .sendText, .sendKeys]
    )
    let heuristicPane = SessionSummary(
      id: "zmx:pi-pane",
      title: "Pi · zmx",
      agent: "pi",
      source: "zmx",
      cwd: "/work/tamok",
      state: .needsYou(reason: .question),
      statusSource: .heuristic,
      updatedAt: Date(),
      capabilities: [.readScreen, .sendText, .sendKeys]
    )
    let keeperSource = StaticSessionSource(id: "keeper", sessions: [oscPane])
    let zmxSource = StaticSessionSource(id: "zmx", sessions: [heuristicPane])
    let registry = SessionRegistry(refreshInterval: .seconds(120))
    await registry.register(keeperSource)
    await registry.register(zmxSource)
    await registry.register(pi)
    await registry.start()
    defer { Task { await registry.stop() } }

    #expect(await registry.session("keeper:pi-pane")?.state == .needsYou(reason: .permission))
    #expect(await registry.session("zmx:pi-pane")?.state == .unknown)
  }

  @Test func startModelCatalogAndAgentLaunchSupportPiStartAndResume() throws {
    let sampleHelp = """
    pi - AI coding assistant with read, bash, edit, write tools

    Usage:
      pi [options] [--] [@files...] [messages...]

    Options:
      --model <pattern>              Model pattern or ID
      --mode <mode>                  Output mode: text (default), json, or rpc
      --session <path|id>            Open a session by file path or full/partial ID
      --thinking <level>             Set thinking level: off, minimal, low, medium, high, xhigh, max
    """
    #expect(StartModelCatalog.recognizes(sampleHelp, for: .pi))
    #expect(!StartModelCatalog.recognizes("unrelated tool --help", for: .pi))

    let fresh = try AgentLaunch(cwd: "/work/app", agent: .pi, brief: "Fix failing tests")
    #expect(fresh.arguments == ["pi"])
    #expect(fresh.brief == "Fix failing tests")

    let id = "2ce610f7-458d-4a55-bf0a-de85d0029fa5"
    let resumed = try AgentLaunch(cwd: "/work/app", agent: .pi, brief: "", conversationId: id)
    #expect(resumed.arguments == ["pi", "--session", id])

    #expect(throws: WireError.self) {
      _ = try AgentLaunch(cwd: "/work/app", agent: .pi, brief: "", conversationId: "not-a-uuid")
    }
  }

  @Test func recentConversationsIncludesMatchingPiSessions() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let uuid = "2ce610f7-458d-4a55-bf0a-de85d0029fa5"
    let header = "{\"type\":\"session\",\"version\":3,\"id\":\"\(uuid)\","
      + "\"timestamp\":\"2026-12-12T10:00:00Z\",\"cwd\":\"/work/app\"}"
    let message = "{\"type\":\"message\",\"id\":\"m1\",\"parentId\":null,"
      + "\"timestamp\":\"2026-12-12T10:00:01Z\",\"message\":{\"role\":\"user\",\"content\":\"Hello\"}}"
    let piJSONL = header + "\n" + message + "\n"
    _ = try temp.write("pi-sessions/--work-app--/one.jsonl", Data(piJSONL.utf8))
    let otherJSONL = piJSONL.replacingOccurrences(of: "/work/app", with: "/work/other")
      .replacingOccurrences(of: uuid, with: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee")
    _ = try temp.write("pi-sessions/--work-other--/two.jsonl", Data(otherJSONL.utf8))

    let reader = RecentConversations(
      claude: temp.url.appending(path: ".claude"),
      codex: temp.url.appending(path: ".codex"),
      pi: { PiSessionDirectory(temp.url.appending(path: "pi-sessions").path) }
    )
    let list = await reader.list(path: "/work/app")
    #expect(list.count == 1)
    #expect(list.first?.agent == .pi)
    #expect(list.first?.id == uuid)
  }
}

private actor StaticSessionSource: SessionSource {
  nonisolated let id: String
  let sessions: [SessionSummary]

  init(id: String, sessions: [SessionSummary]) {
    self.id = id
    self.sessions = sessions
  }

  nonisolated func changes() -> AsyncStream<Void> {
    AsyncStream { $0.finish() }
  }

  func discover() async throws -> [SessionSummary] {
    sessions
  }

  func transcript(sessionID _: String, limit _: Int) async throws -> [TranscriptEntry] {
    throw SourceError.notSupported
  }

  func screen(sessionID _: String) async throws -> ScreenSnapshot? {
    throw SourceError.notSupported
  }

  func send(text _: String, sessionID _: String) async throws {
    throw SourceError.notSupported
  }

  func send(key _: TerminalKey, sessionID _: String) async throws {
    throw SourceError.notSupported
  }

  func answer(permissionID _: String, decision _: PermissionDecision, sessionID _: String) async throws {
    throw SourceError.notSupported
  }
}
