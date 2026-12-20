import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

/// A start's brief never appears in process arguments; it reaches only the new session, once, when ready.
@Suite(.timeLimit(.minutes(5)))
struct StartBriefTests {
  static let marker = "synthetic-brief-marker-7f3a"

  @Test func theBriefReachesOnlyTheNewSessionThroughStdinOnce() async throws {
    let runner = FakeCommandRunner { _ in .ok("") }
    let terminal = MarkerTerminal(runner: runner, readyAfter: 3)
    let world = try await StartWorld.make(terminal: terminal)
    defer { world.cleanup() }
    await world.service.useBriefWait(StartBriefWait(timeout: .seconds(10), interval: .milliseconds(1)))

    let result = await world.service.start(Self.request(world), requestId: "brief", deviceId: world.device)

    #expect(result.error == nil)
    let sessionId = try #require(result.sessionId)
    let calls = runner.requests
    #expect(calls.contains { $0.arguments.first == "new-pane" })
    #expect(!calls.contains { request in request.arguments.contains { $0.contains(Self.marker) } })
    let deliveries = calls.filter { $0.stdin == Data(Self.marker.utf8) }
    #expect(deliveries.count == 1)
    #expect(deliveries.first?.arguments == ["paste", "--pane", sessionId.replacingOccurrences(of: "marker:", with: "")])
    #expect(await terminal.received == [Self.marker])
    // A repeated request id returns the first result without starting or typing again.
    #expect(await world.service.start(Self.request(world), requestId: "brief", deviceId: world.device) == result)
    #expect(await terminal.received == [Self.marker])
  }

  @Test func theBriefWaitsUntilTheExpectedAgentStartsInsteadOfTypingIntoABareShell() async throws {
    let runner = FakeCommandRunner { _ in .ok("") }
    let terminal = MarkerTerminal(runner: runner, readyAfter: 0, agentAfter: 3)
    let world = try await StartWorld.make(terminal: terminal)
    defer { world.cleanup() }
    await world.service.useBriefWait(StartBriefWait(timeout: .seconds(10), interval: .milliseconds(1)))

    let result = await world.service.start(Self.request(world), requestId: "shell-race", deviceId: world.device)

    #expect(result.error == nil)
    #expect(await terminal.received == [Self.marker])
    #expect(await terminal.sentWhileShell == false)
  }

  @Test func aSessionThatIsNotAtItsPromptNeverReceivesTheBrief() async throws {
    let runner = FakeCommandRunner { _ in .ok("") }
    let terminal = MarkerTerminal(runner: runner, readyAfter: .max, waitingState: .needsYou(reason: .permission))
    let world = try await StartWorld.make(terminal: terminal)
    defer { world.cleanup() }
    await world.service.useBriefWait(StartBriefWait(timeout: .milliseconds(50), interval: .milliseconds(1)))

    let result = await world.service.start(Self.request(world), requestId: "dialog", deviceId: world.device)

    #expect(result.sessionId != nil)
    #expect(result.error?.code == .adapterFailed && result.error?.noSessionInput == true)
    #expect(await terminal.received.isEmpty)
    #expect(!runner.requests.contains { $0.stdin != nil })
    #expect(!runner.requests.contains { request in request.arguments.contains { $0.contains(Self.marker) } })
  }

  @Test func anEmptyBriefStartsWithoutTyping() async throws {
    let runner = FakeCommandRunner { _ in .ok("") }
    let terminal = MarkerTerminal(runner: runner, readyAfter: 0)
    let world = try await StartWorld.make(terminal: terminal)
    defer { world.cleanup() }
    var request = Self.request(world)
    request.brief = ""
    let result = await world.service.start(request, requestId: "empty", deviceId: world.device)
    #expect(result.error == nil && result.sessionId != nil)
    #expect(await terminal.received.isEmpty)
  }

  /// Review 16: the phone may keep the CLI default model and choose only a permission mode. The production start
  /// service starts that with the mode's flags and no model flag.
  @Test func aPermissionModeAloneStartsWithTheAgentsDefaultModel() async throws {
    let runner = FakeCommandRunner { _ in .ok("") }
    let terminal = MarkerTerminal(runner: runner, readyAfter: 0)
    let world = try await StartWorld.make(terminal: terminal)
    defer { world.cleanup() }
    var request = Self.request(world)
    request.brief = ""
    let result = await world.service.start(
      request, requestId: "plan-only", deviceId: world.device, settings: StartSettings(permission: .plan)
    )
    #expect(result.error == nil && result.sessionId != nil)
    let started = try #require(runner.requests.first { $0.arguments.first == "new-pane" }?.arguments)
    #expect(started.suffix(3) == ["claude", "--permission-mode", "plan"])
    #expect(!started.contains("--model"))
  }

  @Test func aZmxBriefReachesTheVerifiedRowOfTheStartedTerminal() async throws {
    let zmx = try ZmxSourceTests.makeWorld()
    defer { zmx.temp.cleanup() }
    let world = try await StartWorld.make(terminal: zmx.source)
    defer { world.cleanup() }
    await world.service.useBriefWait(StartBriefWait(timeout: .seconds(10), interval: .milliseconds(1)))
    // A start returns the terminal name. Its row is addressed by the verified instance once discovered.
    try await world.service.deliverBrief(Self.marker, sessionId: "zmx:supa-codex", sourceId: "zmx")
    let row = try #require(await world.service.startedSession("zmx:supa-codex"))
    #expect(row.id.hasPrefix("zmx:supa-codex~"))
    #expect(zmx.transport.writes.map(\.target) == ["supa-codex", "supa-codex"])
    #expect(zmx.transport.writes.first?.bytes.contains(Self.marker) == true)
    #expect(!zmx.runner.requests.contains { $0.arguments.first == "send" })
  }

  @Test func zellijRefusesBriefsAndTextBeforeRunningAnything() async throws {
    let runner = FakeCommandRunner { request in
      request.arguments == ["list-sessions", "-n"] ? .ok("test [Created 1s ago]\n") : .ok("terminal_3\n")
    }
    let (source, target) = StartAdapterTests.cliSource("zellij", runner: runner)
    let launch = try AgentLaunch(cwd: "/tmp", agent: .claude, brief: Self.marker)
    await #expect(throws: ZellijSource.noPrivateText) {
      try await source.start(launch, targetId: target)
    }
    await #expect(throws: SourceError.notSupported) {
      try await source.send(text: Self.marker, sessionID: "zellij:test:terminal_3")
    }
    await #expect(throws: SourceError.notSupported) {
      try await source.paste(text: Self.marker, sessionID: "zellij:test:terminal_3")
    }
    #expect(runner.requests.isEmpty)
  }

  static func request(_ world: StartWorld) -> StartSessionRequest {
    StartSessionRequest(
      sourceId: "marker", targetId: "marker", place: world.request.place, agent: .claude, brief: marker
    )
  }
}

/// A terminal behind an injected command runner. Starting runs one `new-pane` command with the launch
/// arguments; text goes to `paste` on stdin. The new session reports `waitingState` for `readyAfter`
/// discoveries, then idle.
actor MarkerTerminal: SessionSource {
  nonisolated let id = "marker"
  private let runner: any CommandRunner
  private let readyAfter: Int
  private let agentAfter: Int
  private let waitingState: SessionState
  private var sessions: [String: Int] = [:]
  private(set) var received: [String] = []
  private(set) var sentWhileShell = false

  init(runner: any CommandRunner, readyAfter: Int, agentAfter: Int = 0, waitingState: SessionState = .unknown) {
    self.runner = runner
    self.readyAfter = readyAfter
    self.agentAfter = agentAfter
    self.waitingState = waitingState
  }

  func startTargets(path _: String) async throws -> [StartTarget] {
    [StartTarget(id: id, sourceId: id, title: "Marker terminal")]
  }

  func start(_ launch: AgentLaunch, targetId _: String) async throws -> String {
    let raw = "pane-\(sessions.count + 1)"
    _ = try await runner.run(CommandRequest("/marker-terminal", ["new-pane", "--cwd", launch.cwd, "--"] + launch.argv))
    sessions[raw] = 0
    return raw
  }

  func discover() async throws -> [SessionSummary] {
    sessions.keys.sorted().map { raw in
      let looks = sessions[raw, default: 0]
      sessions[raw] = looks + 1
      return SessionSummary(
        id: raw, title: raw, agent: looks >= agentAfter ? "claude" : "shell", source: id, cwd: "/tmp",
        state: looks >= readyAfter ? .idle : waitingState, statusSource: .hook, updatedAt: Date(),
        capabilities: [.readScreen, .sendText, .sendKeys]
      )
    }
  }

  nonisolated func changes() -> AsyncStream<Void> {
    AsyncStream { _ in }
  }

  func transcript(sessionID _: String, limit _: Int) async throws -> [TranscriptEntry] {
    []
  }

  func screen(sessionID _: String) async throws -> ScreenSnapshot? {
    nil
  }

  func send(text: String, sessionID: String) async throws {
    guard let looks = sessions[sessionID] else { throw SourceError.unknownSession(sessionID) }
    if looks <= agentAfter {
      sentWhileShell = true
    }
    _ = try await runner.run(CommandRequest("/marker-terminal", ["paste", "--pane", sessionID], stdin: Data(text.utf8)))
    received.append(text)
  }

  func send(key _: TerminalKey, sessionID _: String) async throws {
    throw SourceError.notSupported
  }

  func answer(permissionID _: String, decision _: PermissionDecision, sessionID _: String) async throws {
    throw SourceError.notSupported
  }
}
