import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

/// Deterministic host tests for transient `ps` / `lsof` / `lstart` / `zmx ls` failures (`TAM-273`).
@Suite(.timeLimit(.minutes(5)))
struct TransientScanContinuityTests {
  @Test(arguments: [ContinuityFailureMode.timeout, .truncated])
  func zmxTransientPsFailurePreservesGeminiAndSessionIDReadOnly(_ mode: ContinuityFailureMode) async throws {
    let world = try ContinuityWorld.make()
    defer { world.temp.cleanup() }
    let registry = SessionRegistry()
    await registry.register(world.source)
    await registry.refreshAll()

    let healthy = try #require(await registry.sessions.first)
    #expect(healthy.agent == "gemini")
    #expect(healthy.id.hasSuffix("~\(ContinuityWorld.convA)"))
    #expect(healthy.capabilities.contains([.sendText, .sendKeys, .readTranscript]))

    world.toggles.psMode.withLock { $0 = mode }
    world.clock.advance(by: 2)
    await registry.refreshAll()

    let degraded = try #require(await registry.session(healthy.id))
    #expect(degraded.agent == "gemini", "must never downgrade to shell on incomplete ps")
    #expect(degraded.capabilities.contains(.readTranscript))
    #expect(degraded.capabilities.isDisjoint(with: [.sendText, .sendKeys, .answerPermission]))
    #expect(await registry.inventories["zmx"]?.complete == false)
    await #expect(throws: SourceError.self) {
      try await world.source.send(text: "blocked while degraded", sessionID: healthy.id)
    }
    #expect(world.transport.writes.isEmpty)

    world.toggles.psMode.withLock { $0 = .healthy }
    world.clock.advance(by: 2)
    await registry.refreshAll()

    let recovered = try #require(await registry.session(healthy.id))
    #expect(recovered.agent == "gemini")
    #expect(recovered.capabilities.contains([.sendText, .sendKeys, .readTranscript]))
    #expect(await registry.inventories["zmx"]?.complete == true)
  }

  @Test func zmxCompletePsScanDowngradesImmediatelyOnGenuineAgentExit() async throws {
    let world = try ContinuityWorld.make()
    defer { world.temp.cleanup() }
    let first = try #require(try await world.source.discover().first)
    #expect(first.agent == "gemini")

    world.toggles.psOutput.withLock { $0 = "10005 1 /usr/bin/login -flp example /bin/zsh\n20005 10005 -zsh\n" }
    world.clock.advance(by: 1)
    let afterExit = try #require(try await world.source.discover().first)
    #expect(afterExit.agent == "shell")
    #expect(afterExit.state == .idle)
  }

  @Test func zmxSustainedPsFailureExpiresAfterGraceWindow() async throws {
    let world = try ContinuityWorld.make()
    defer { world.temp.cleanup() }
    #expect(try await world.source.discover().first?.agent == "gemini")

    world.toggles.psMode.withLock { $0 = .timeout }
    world.clock.advance(by: 5)
    #expect(try await world.source.discover().first?.agent == "gemini")

    world.clock.advance(by: 16)
    let expired = try #require(try await world.source.discover().first)
    #expect(expired.agent == "shell")
  }

  @Test func zmxTransientAuxiliaryLookupFailurePreservesGeminiSessionID() async throws {
    let world = try ContinuityWorld.make()
    defer { world.temp.cleanup() }
    let registry = SessionRegistry()
    await registry.register(world.source)
    await registry.refreshAll()
    let healthy = try #require(await registry.sessions.first)
    #expect(healthy.id.hasSuffix("~\(ContinuityWorld.convA)"))

    for target in ContinuityWorld.Auxiliary.allCases {
      world.setAuxiliary(target, to: .timeout)
      world.clock.advance(by: 2)
      await registry.refreshAll()
      let carried = try #require(await registry.session(healthy.id))
      #expect(carried.agent == "gemini")
      #expect(carried.capabilities.isDisjoint(with: [.sendText, .sendKeys]))
      world.setAuxiliary(target, to: .healthy)
      world.clock.advance(by: 2)
      await registry.refreshAll()
      #expect(await registry.session(healthy.id)?.capabilities.contains(.sendText) == true)
    }
  }

  @Test func zmxSingleSessionErrorLineSurvivesWithinGraceWindow() async throws {
    let world = try ContinuityWorld.make()
    defer { world.temp.cleanup() }
    let registry = SessionRegistry()
    await registry.register(world.source)
    await registry.refreshAll()
    let healthy = try #require(await registry.sessions.first)

    world.toggles.zmxListOutput.withLock { $0 = "name=supa-gemini\terr=timeout\tstatus=1\n" }
    world.clock.advance(by: 2)
    await registry.refreshAll()

    let kept = try #require(await registry.session(healthy.id))
    #expect(kept.agent == "gemini")
    #expect(kept.capabilities.isDisjoint(with: [.sendText, .sendKeys]))
    #expect(await registry.inventories["zmx"]?.complete == false)

    world.clock.advance(by: 16)
    await registry.refreshAll()
    #expect(await registry.session(healthy.id) == nil)
  }

  @Test func plainTerminalThrowsOnIncompleteProcessTableLeavingRegistryIntact() async throws {
    let fail = Mutex(false)
    let home = try AgentHome.make()
    defer { home.cleanup() }
    let psRow = "500 1 ?? Ghostty\n20001 500 ttys001 -zsh\n30001 20001 ttys001 claude\n"
    let runner = FakeCommandRunner { request in
      if request.executable == "/bin/ps", request.arguments.contains("pid=,ppid=,tty=,command=") {
        return fail.withLock { $0 } ? nil : .ok(psRow)
      }
      return home.respondCommon(request)
    }
    let source = PlainTerminalSource(
      runner: runner, claude: home.claude(runner: runner), codex: home.codex(),
      worktrees: WorktreeResolver(runner: runner)
    )
    let registry = SessionRegistry()
    await registry.register(source)
    await registry.refreshAll()
    let id = "terminal:\(AgentHome.sessionID)"
    #expect(await registry.session(id)?.agent == "claude")

    fail.withLock { $0 = true }
    await #expect(throws: SourceError.self) { _ = try await source.discover() }
    await registry.refreshAll()
    #expect(await registry.session(id)?.agent == "claude", "failed ps must not drop existing plain-terminal rows")
    #expect(await registry.inventories["terminal"] == nil)
  }

  @Test func tmuxTransientPsFailurePreservesLiveAgentReadOnly() async throws {
    let home = try AgentHome.make()
    defer { home.cleanup() }
    let clock = ContinuityClock()
    let psFailed = Mutex(false)
    let runner = FakeCommandRunner { request in
      if request.executable == "/fake/tmux", request.arguments.contains("list-panes") {
        return .ok("%1\t20001\tdev\t0\t0\t0\t120\t40\t1\t\(AgentHome.claudeCwd)\tzsh\n")
      }
      if request.executable == "/bin/ps", request.arguments.first == "-axo" {
        return psFailed.withLock { $0 } ? nil : .ok("20001 1 -zsh\n30001 20001 claude\n")
      }
      return home.respondCommon(request)
    }
    var config = TmuxSource.Configuration(tmuxPath: "/fake/tmux", sockets: { ["/tmp/tmux-test/default"] })
    config.graceWindow = 15
    config.now = { clock.now.withLock { $0 } }
    let tmux = TmuxSource(
      configuration: config, runner: runner, claude: home.claude(runner: runner),
      codex: home.codex(), worktrees: WorktreeResolver(runner: runner)
    )
    let healthy = try #require(try await tmux.discover().first)
    #expect(healthy.agent == "claude" && healthy.capabilities.contains(.sendText))

    psFailed.withLock { $0 = true }
    clock.advance(by: 2)
    let degraded = try #require(try await tmux.discover().first)
    #expect(degraded.agent == "claude")
    #expect(degraded.capabilities.isDisjoint(with: [.sendText, .sendKeys]))

    psFailed.withLock { $0 = false }
    clock.advance(by: 2)
    let recovered = try #require(try await tmux.discover().first)
    #expect(recovered.agent == "claude" && recovered.capabilities.contains(.sendText))
  }
}

enum ContinuityFailureMode: Sendable {
  case healthy
  case timeout
  case truncated
}

private final class ContinuityClock: Sendable {
  let now: Mutex<Date>

  init(_ start: Date = Date(timeIntervalSince1970: 1_796_700_000)) {
    now = Mutex(start)
  }

  func advance(by seconds: TimeInterval) {
    now.withLock { $0 = $0.addingTimeInterval(seconds) }
  }
}

private final class ContinuityWorld {
  enum Auxiliary: CaseIterable {
    case lsofCwd, lstart, openLock
  }

  let temp: TempDirectory
  let transport: ZmxFixtureTransport
  let source: ZmxSource
  let clock: ContinuityClock
  let toggles: Toggles

  static let convA = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
  static let geminiPid: Int32 = 30005
  static let repoCwd = "/Users/example/dev/app"
  static let defaultList = "name=supa-gemini\tpid=10005\tclients=1\tcreated=1795800000\tcwd=\(repoCwd)\tcmd=login"
  static let defaultPs = "10005 1 /usr/bin/login -flp example /bin/zsh\n20005 10005 -zsh\n30005 20005 agy\n"

  private init(
    temp: TempDirectory, transport: ZmxFixtureTransport, source: ZmxSource, clock: ContinuityClock, toggles: Toggles
  ) {
    self.temp = temp
    self.transport = transport
    self.source = source
    self.clock = clock
    self.toggles = toggles
  }

  func setAuxiliary(_ target: Auxiliary, to mode: ContinuityFailureMode) {
    switch target {
    case .lsofCwd: toggles.lsofCwdMode.withLock { $0 = mode }
    case .lstart: toggles.lstartMode.withLock { $0 = mode }
    case .openLock: toggles.openLockMode.withLock { $0 = mode }
    }
  }

  static func make() throws -> ContinuityWorld {
    let temp = try TempDirectory()
    try writeFixtures(in: temp)
    let clock = ContinuityClock()
    let toggles = Toggles()
    let runner = makeRunner(temp: temp, toggles: toggles)
    let transport = ZmxFixtureTransport()
    var config = ZmxSource.Configuration(zmxPath: ZmxConformance.zmx, enterDelay: .zero)
    config.openTerminal = transport.open
    config.instanceID = ZmxFixtureTransport.instance
    config.controllingTTY = { _ in nil }
    config.processFacts = { pid in
      pid == geminiPid ? KernelProcess.Facts(parent: 20005, startSeconds: 1_796_700_000, startMicros: 42) : nil
    }
    config.graceWindow = 15
    config.now = { clock.now.withLock { $0 } }

    let source = ZmxSource(
      configuration: config, runner: runner,
      claude: ClaudeCodeEnricher(
        configuration: .init(baseDirectory: temp.url.appending(path: "claude"), claudeExecutable: nil), runner: runner
      ),
      codex: CodexEnricher(configuration: .init(baseDirectory: temp.url.appending(path: "codex"))),
      gemini: GeminiEnricher(configuration: .init(baseDirectory: temp.url.appending(path: "antigravity-cli"))),
      worktrees: WorktreeResolver(runner: runner)
    )
    return ContinuityWorld(temp: temp, transport: transport, source: source, clock: clock, toggles: toggles)
  }

  final class Toggles: Sendable {
    let psMode = Mutex(ContinuityFailureMode.healthy)
    let psOutput = Mutex(ContinuityWorld.defaultPs)
    let lsofCwdMode = Mutex(ContinuityFailureMode.healthy)
    let lstartMode = Mutex(ContinuityFailureMode.healthy)
    let openLockMode = Mutex(ContinuityFailureMode.healthy)
    let zmxListOutput = Mutex(ContinuityWorld.defaultList)
  }

  private static func writeFixtures(in temp: TempDirectory) throws {
    _ = try temp.write(
      "antigravity-cli/brain/\(convA)/.system_generated/logs/transcript.jsonl",
      Fixture.text("real/gemini/transcript.jsonl")
    )
  }

  private static func makeRunner(temp: TempDirectory, toggles: Toggles) -> FakeCommandRunner {
    let lstart = recentLstart()
    let lockPath = temp.url.appending(path: "antigravity-cli/presence/\(convA).lock").path
    let openLockOutput = "p\(geminiPid)\u{0}f12\u{0}au\u{0}tREG\u{0}n\(lockPath)\u{0}"
    return FakeCommandRunner { request in
      if request.executable == ZmxConformance.zmx {
        return switch request.arguments.first {
        case "version": .ok("zmx\t\t0.8.1\nsocket_dir\t/fixture")
        case "ls": .ok(toggles.zmxListOutput.withLock { $0 })
        case "history": .ok("Gemini ready\n────────────────────\n> ")
        default: nil
        }
      }
      if request.executable == "/bin/ps", request.arguments.first == "-axo" {
        return respond(toggles.psMode.withLock { $0 }, output: toggles.psOutput.withLock { $0 })
      }
      if request.executable == "/bin/ps", request.arguments.first == "-o" {
        return respond(toggles.lstartMode.withLock { $0 }, output: "\(geminiPid) \(lstart)\n")
      }
      if request.executable == "/usr/sbin/lsof", request.arguments.contains("-F0pftan") {
        return respond(toggles.openLockMode.withLock { $0 }, output: openLockOutput)
      }
      if request.executable == "/usr/sbin/lsof" {
        return respond(toggles.lsofCwdMode.withLock { $0 }, output: "p\(geminiPid)\nn\(repoCwd)\np20005\nn\(repoCwd)\n")
      }
      return request.executable == "/usr/bin/git" ? CommandResult(status: 128, stdout: Data()) : nil
    }
  }

  private static func respond(_ mode: ContinuityFailureMode, output: String) -> CommandResult? {
    switch mode {
    case .healthy: .ok(output)
    case .timeout: nil
    case .truncated: CommandResult(status: 0, stdout: Data(output.utf8), truncated: true)
    }
  }

  private static func recentLstart() -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
    return formatter.string(from: Date().addingTimeInterval(-120))
  }
}
