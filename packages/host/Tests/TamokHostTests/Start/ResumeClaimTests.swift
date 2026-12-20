import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct ResumeClaimTests {
  @Test func aRecentConversationCanResumeAgainAfterItsLiveTerminalCloses() async throws {
    let conversation = UUID().uuidString
    let world = try await StartWorld.make(conversations: [
      RecentConversation(id: conversation, agent: .claude, title: "Earlier work", updatedAt: .now),
    ])
    defer { world.cleanup() }
    func resume(_ requestID: String) async -> StartSessionResult {
      await world.service.start(
        world.request, requestId: requestID, deviceId: world.device, conversationId: conversation
      )
    }
    await world.source.add(SessionSummary(
      id: "existing", title: "Existing session", agent: "claude", agentSessionID: conversation, source: "fixture",
      cwd: world.request.place.path, state: .idle, statusSource: .hook, updatedAt: .now
    ))
    await world.service.registry.refreshAll()
    #expect(await resume("already-live").error?.code == .refused)
    await world.source.reset()
    await world.service.registry.refreshAll()
    #expect(await resume("after-exit").error == nil)
    await world.source.reset()
    await world.service.registry.refreshAll()
    #expect(await resume("after-second-exit").error == nil)
  }

  @Test(arguments: [false, true])
  func anotherDeviceCannotResumeWhenTheOriginalSocketDisappears(shellDiscovered: Bool) async throws {
    let runner = ResumeTmux(shellDiscovered: shellDiscovered)
    let (claude, codex) = RealTerminal.emptyEnrichers(dir: "/missing", runner: runner)
    let source = TmuxSource(
      configuration: .init(tmuxPath: "/tmux", sockets: { ["/tmp/original", "/tmp/alternate"] }),
      runner: runner, claude: claude, codex: codex, worktrees: WorktreeResolver(runner: runner)
    )
    let conversation = UUID().uuidString
    let world = try await StartWorld.make(conversations: [
      RecentConversation(id: conversation, agent: .claude, title: "Earlier work", updatedAt: .now),
    ], terminal: source)
    defer { world.cleanup() }
    let (code, _) = try await world.devices.createPairingCode()
    let other = try await world.devices.pair(code: code, deviceName: "Workspace").deviceId
    var request = StartSessionRequest(
      sourceId: "tmux", targetId: "/tmp/original", place: world.request.place, agent: .claude, brief: ""
    )
    let first = await world.service.start(request, requestId: "a", deviceId: world.device, conversationId: conversation)
    let id = try #require(first.sessionId)
    let row = await world.service.registry.session(id)
    #expect(row?.agent == (shellDiscovered ? "shell" : nil))
    #expect(row?.agentSessionID == nil)
    await runner.loseSocket()
    await world.service.registry.refreshAll()
    #expect(await world.service.registry.session(id) == nil)
    request.targetId = "/tmp/absent"
    let staleTarget = await world.service.start(
      request,
      requestId: "absent",
      deviceId: other,
      conversationId: conversation
    )
    #expect(staleTarget.error?.message.contains("Already resuming") == true)
    request.targetId = "/tmp/alternate"
    let retry = await world.service.start(request, requestId: "b", deviceId: other, conversationId: conversation)
    #expect(retry.error?.message.contains("Already resuming") == true)
    #expect(retry.error?.resumeClaimToCancel == nil)
    #expect(await runner.launchedOn == ["/tmp/original"])
  }

  @Test func identifiedTmuxConversationCannotResumeAfterAPartialScan() async throws {
    let home = try AgentHome.make()
    defer { home.cleanup() }
    let runner = ResumeTmux(shellDiscovered: true, home: home)
    let source = TmuxSource(
      configuration: .init(tmuxPath: "/tmux", sockets: { ["/tmp/original", "/tmp/alternate"] }),
      runner: runner, claude: home.claude(runner: runner), codex: home.codex(),
      worktrees: WorktreeResolver(runner: runner)
    )
    let conversation = AgentHome.sessionID
    let world = try await StartWorld.make(conversations: [
      RecentConversation(id: conversation, agent: .claude, title: "Earlier work", updatedAt: .now),
    ], terminal: source)
    defer { world.cleanup() }
    var request = StartSessionRequest(
      sourceId: "tmux", targetId: "/tmp/original", place: world.request.place, agent: .claude, brief: ""
    )
    let first = await world.service.start(
      request,
      requestId: "first",
      deviceId: world.device,
      conversationId: conversation
    )
    let id = try #require(first.sessionId)
    #expect(await world.service.registry.session(id)?.agentSessionID == conversation)
    #expect(await world.service.registry.resumeClaims.isEmpty)
    await runner.loseSocket()
    await world.service.registry.refreshAll()
    #expect(await world.service.registry.session(id) == nil)
    let (code, _) = try await world.devices.createPairingCode()
    let other = try await world.devices.pair(code: code, deviceName: "Workspace").deviceId
    request.targetId = "/tmp/alternate"
    let retry = await world.service.start(request, requestId: "retry", deviceId: other, conversationId: conversation)
    #expect(retry.error?.message.contains("Can't verify") == true)
    #expect(await runner.launchedOn == ["/tmp/original"])
  }

  @Test func lostKittyLaunchReplyKeepsTheClaimAcrossDevices() async throws {
    let transport = FakeKittyTransport(replies: [
      "ls": JSONTest.data(["ok": true, "data": "[]"]),
      "launch": Data(),
    ])
    let runner = FakeCommandRunner { _ in .ok("") }
    let (claude, codex) = RealTerminal.emptyEnrichers(dir: "/missing", runner: runner)
    let source = KittySource(
      configuration: .init(sockets: { ["/tmp/kitty"] }), transport: transport,
      runner: runner, claude: claude, codex: codex, worktrees: WorktreeResolver(runner: runner)
    )
    let conversation = UUID().uuidString
    let world = try await StartWorld.make(conversations: [
      RecentConversation(id: conversation, agent: .claude, title: "Earlier work", updatedAt: .now),
    ], terminal: source)
    defer { world.cleanup() }
    let request = StartSessionRequest(
      sourceId: source.id, targetId: "/tmp/kitty", place: world.request.place, agent: .claude, brief: ""
    )
    let first = await world.service.start(
      request,
      requestId: "first",
      deviceId: world.device,
      conversationId: conversation
    )
    #expect(first.error?.message.contains("did not confirm") == true)
    await world.service.registry.refreshAll()
    let (code, _) = try await world.devices.createPairingCode()
    let other = try await world.devices.pair(code: code, deviceName: "Workspace").deviceId
    let retry = await world.service.start(request, requestId: "retry", deviceId: other, conversationId: conversation)
    #expect(retry.error?.message.contains("Already resuming") == true)
    #expect(transport.commands.filter { $0["cmd"] as? String == "launch" }.count == 1)
  }

  @Test func timedOutClaimRequiresExplicitCancellationAndSurvivesRestart() async throws {
    let dir = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let conversation = try #require(ResumeConversation(agent: .claude, id: UUID().uuidString))
    let first = SessionRegistry(stateDirectory: dir, now: { .distantPast })
    let original = try await first.claimResume(conversation)
    try await first.finishResumeStart(conversation, claimID: original, failed: false)
    await #expect(throws: WireError.self) { try await first.cancelResumeClaim(original) }
    let restarted = SessionRegistry(stateDirectory: dir)
    do {
      _ = try await restarted.claimResume(conversation)
      Issue.record("The host lost the original claim.")
    } catch let refusal as WireError {
      #expect(refusal.resumeClaimToCancel == original)
    }
    try await restarted.cancelResumeClaim(original)
    let replacement = try await restarted.claimResume(conversation)
    #expect(replacement != original)
    await #expect(throws: WireError.self) { try await restarted.cancelResumeClaim(original) }
    await #expect(throws: WireError.self) { _ = try await restarted.claimResume(conversation) }
  }

  @Test func aFailedLaunchReleasesTheReservation() async throws {
    let conversation = UUID().uuidString
    let runner = PausedLaunch(failFirst: true)
    runner.release.finish()
    let terminal = MarkerTerminal(runner: runner, readyAfter: 0)
    let world = try await StartWorld.make(conversations: [
      RecentConversation(id: conversation, agent: .claude, title: "Earlier work", updatedAt: .now),
    ], terminal: terminal)
    defer { world.cleanup() }
    let request = StartSessionRequest(
      sourceId: "marker", targetId: "marker", place: world.request.place, agent: .claude, brief: ""
    )
    let failure = await world.service.start(
      request,
      requestId: "failure",
      deviceId: world.device,
      conversationId: conversation
    )
    #expect(failure.error != nil)
    let retry = await world.service.start(
      request,
      requestId: "retry",
      deviceId: world.device,
      conversationId: conversation
    )
    #expect(retry.error == nil)
    #expect(await runner.starts == 2)
  }

  @Test func concurrentDevicesAndLateDiscoveryShareOneLaunch() async throws {
    let conversation = UUID().uuidString
    let runner = PausedLaunch()
    defer { runner.release.finish() }
    let terminal = MarkerTerminal(runner: runner, readyAfter: 0)
    let world = try await StartWorld.make(conversations: [
      RecentConversation(id: conversation, agent: .claude, title: "Earlier work", updatedAt: .now),
    ], terminal: terminal)
    defer { world.cleanup() }
    let (code, _) = try await world.devices.createPairingCode()
    let other = try await world.devices.pair(code: code, deviceName: "Workspace").deviceId
    let request = StartSessionRequest(
      sourceId: "marker",
      targetId: "marker",
      place: world.request.place,
      agent: .claude,
      brief: ""
    )
    let first = Task {
      await world.service.start(request, requestId: "phone", deviceId: world.device, conversationId: conversation)
    }
    try await eventually { await runner.starts == 1 }
    let second = await world.service.start(request, requestId: "mac", deviceId: other, conversationId: conversation)
    #expect(second.error?.code == .refused)
    runner.release.finish()
    #expect(await first.value.error == nil)
    // The marker terminal has appeared, but still has no native conversation ID.
    let late = await world.service.start(request, requestId: "later", deviceId: other, conversationId: conversation)
    #expect(late.error?.code == .refused)
    #expect(await runner.starts == 1)
  }
}

private actor PausedLaunch: CommandRunner {
  nonisolated let release: AsyncStream<Void>.Continuation
  private let wait: AsyncStream<Void>
  private(set) var starts = 0

  private let failFirst: Bool

  init(failFirst: Bool = false) {
    self.failFirst = failFirst
    (wait, release) = AsyncStream.makeStream()
  }

  func run(_: CommandRequest) async throws -> CommandResult {
    starts += 1
    if starts == 1 {
      for await _ in wait {}
      if failFirst {
        throw CommandRunnerError.launchFailed("Fixture launch failed.")
      }
    }
    return .ok("")
  }
}

private actor ResumeTmux: CommandRunner {
  private(set) var launchedOn: [String] = []
  private var shellDiscovered: Bool

  private let home: AgentHome?

  init(shellDiscovered: Bool, home: AgentHome? = nil) {
    self.home = home
    self.shellDiscovered = shellDiscovered
  }

  func loseSocket() {
    shellDiscovered = false
  }

  func run(_ request: CommandRequest) async throws -> CommandResult {
    if request.executable == "/bin/ps", request.arguments.contains("pid=,ppid=,command=") {
      return .ok(home == nil ? "20001 1 -zsh" : TmuxConformance.processes)
    }
    if let result = home?.respondCommon(request) {
      return result
    }
    if request.arguments.contains("new-window") {
      launchedOn.append(request.arguments[1])
      return .ok("%1\n")
    }
    if request.arguments.contains("list-panes"), request.arguments.contains("/tmp/original") {
      if launchedOn.isEmpty {
        return .ok("")
      }
      if shellDiscovered {
        return .ok("%1\t20001\twork\t0\t0\t0\t80\t24\t1\t/tmp\tshell\n")
      }
      return CommandResult(status: 1, stdout: Data(), stderr: Data(
        "error connecting to /tmp/original (No such file or directory)".utf8
      ))
    }
    return .ok("")
  }
}
