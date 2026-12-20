import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

private final class GeminiTestWorld: Sendable {
  final class State: Sendable {
    let processes: Mutex<String>
    let openLocks: Mutex<[Int32: Set<String>]>
    let kernelFacts: Mutex<KernelProcess.Facts?>

    init(processes: String, openLocks: [Int32: Set<String>], kernelFacts: KernelProcess.Facts?) {
      self.processes = Mutex(processes)
      self.openLocks = Mutex(openLocks)
      self.kernelFacts = Mutex(kernelFacts)
    }
  }

  static let convA = "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
  static let convB = "bbbbbbbb-cccc-4ddd-8eee-ffffffffffff"
  static let geminiPid: Int32 = 30005
  static let repoCwd = "/Users/example/dev/app"

  let temp: TempDirectory
  let transport: ZmxFixtureTransport
  let source: ZmxSource
  let state: State

  init() throws {
    let temp = try TempDirectory()
    self.temp = temp
    try Self.populateFixtureFiles(in: temp)

    let state = State(
      processes: """
      10005 1 /usr/bin/login -flp example /bin/zsh
      20005 10005 -zsh
      \(Self.geminiPid) 20005 agy --model gemini-4-neon-xhigh --effort xhigh
      10006 1 /usr/bin/login -flp example /bin/zsh
      20006 10006 -zsh
      30006 20006 agy usage
      """,
      openLocks: [Self.geminiPid: [Self.convA]],
      kernelFacts: KernelProcess.Facts(parent: 20005, startSeconds: 1_796_700_000, startMicros: 42)
    )
    self.state = state

    let runner = Self.makeRunner(state: state, lstart: Self.recentLstart())
    var geminiConfig = GeminiEnricher.Configuration(baseDirectory: temp.url.appending(path: "antigravity-cli"))
    geminiConfig.openConversationIDs = { _, _, _ in state.openLocks.withLock { $0 } }

    let transport = ZmxFixtureTransport()
    self.transport = transport
    var config = ZmxSource.Configuration(zmxPath: ZmxConformance.zmx, enterDelay: .milliseconds(1))
    config.openTerminal = transport.open
    config.instanceID = ZmxFixtureTransport.instance
    config.controllingTTY = { _ in nil }
    config.processFacts = { pid in pid == Self.geminiPid ? state.kernelFacts.withLock { $0 } : nil }

    source = ZmxSource(
      configuration: config,
      runner: runner,
      claude: ClaudeCodeEnricher(
        configuration: .init(baseDirectory: temp.url.appending(path: "claude"), claudeExecutable: nil),
        runner: runner
      ),
      codex: CodexEnricher(configuration: .init(baseDirectory: temp.url.appending(path: "codex"))),
      gemini: GeminiEnricher(configuration: geminiConfig),
      worktrees: WorktreeResolver(runner: runner)
    )
  }

  func cleanup() {
    temp.cleanup()
  }

  static func populateFixtureFiles(in temp: TempDirectory) throws {
    _ = try temp.write(
      "antigravity-cli/brain/\(convA)/.system_generated/logs/transcript.jsonl",
      Fixture.text("real/gemini/transcript.jsonl")
    )
    _ = try temp.write(
      "antigravity-cli/cache/conversation_metadata.json",
      Fixture.text("real/gemini/conversation_metadata.json")
    )
    _ = try temp.write(
      "antigravity-cli/cache/last_conversations.json",
      Fixture.text("real/gemini/last_conversations.json")
    )
  }

  static func recentLstart() -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
    return formatter.string(from: Date().addingTimeInterval(-120))
  }

  private static func makeRunner(state: State, lstart: String) -> FakeCommandRunner {
    let list = [
      "name=supa-gemini\tpid=10005\tclients=1\tcreated=1795800000\tcwd=\(repoCwd)\tcmd=login",
      "name=supa-usage\tpid=10006\tclients=1\tcreated=1795800000\tcwd=\(repoCwd)\tcmd=login",
    ].joined(separator: "\n")
    let lsof = [
      "p\(geminiPid)", "n\(repoCwd)", "p20005", "n\(repoCwd)",
      "p30006", "n\(repoCwd)", "p20006", "n\(repoCwd)",
    ].joined(separator: "\n")
    return FakeCommandRunner { request in
      if request.executable == ZmxConformance.zmx {
        return switch request.arguments.first {
        case "version": .ok("zmx\t\t0.8.1\nsocket_dir\t/fixture")
        case "ls": .ok(list)
        case "history": .ok("Gemini ready\n────────────────────\n> ")
        default: nil
        }
      }
      if request.executable == "/bin/ps", request.arguments.first == "-axo" {
        return .ok(state.processes.withLock { $0 })
      }
      if request.executable == "/bin/ps", request.arguments.first == "-o" {
        return .ok("\(geminiPid) \(lstart)\n")
      }
      if request.executable == "/usr/sbin/lsof" {
        return .ok(lsof)
      }
      if request.executable == "/usr/bin/git" {
        return CommandResult(status: 128, stdout: Data())
      }
      return nil
    }
  }
}

@Suite(.timeLimit(.minutes(5)))
struct GeminiAdapterIntegrationTests {
  @Test func zmxDiscoversInteractiveGeminiReadsTranscriptAndDeliversVerifiedBracketedPaste() async throws {
    let world = try GeminiTestWorld()
    defer { world.cleanup() }

    let sessions = try await world.source.discover()
    let geminiRow = try #require(sessions.first { $0.id.hasPrefix("zmx:supa-gemini~") })
    #expect(geminiRow.agent == "gemini")
    #expect(geminiRow.agentSessionID == GeminiTestWorld.convA)
    #expect(geminiRow.title == "Fix parser timeout")
    #expect(geminiRow.preview == "Updated the parser timeout to 5 seconds and verified the fix.")
    #expect(geminiRow.state == .idle && geminiRow.statusSource == .stateFile)
    #expect(geminiRow.model?.name == "gemini-4-neon" && geminiRow.model?.effort == "xhigh")
    #expect(geminiRow.codexConversationScope == nil)
    #expect(geminiRow.capabilities.contains([
      .readScreen, .readTranscript, .sendText, .sendKeys, .readTerminalHistory,
    ]))

    let usageRow = try #require(sessions.first { $0.id.hasPrefix("zmx:supa-usage~") })
    #expect(usageRow.agent == "shell" && !usageRow.capabilities.contains(.readTranscript))

    let entries = try await world.source.transcript(sessionID: geminiRow.id, limit: 20)
    #expect(entries.map(\.role) == [.user, .tool, .tool, .tool, .assistant])

    try await world.source.send(text: "Add a regression test", sessionID: geminiRow.id)
    #expect(world.transport.writes == [
      PtyWrite(target: "supa-gemini", bytes: "\u{1B}[200~Add a regression test\u{1B}[201~"),
      PtyWrite(target: "supa-gemini", bytes: "\r"),
    ])
  }

  @Test func zmxRefusesWriteIfAgyExitedOrReplacedByAnotherProcess() async throws {
    let world = try GeminiTestWorld()
    defer { world.cleanup() }
    let row = try #require(try await world.source.discover().first { $0.id.hasPrefix("zmx:supa-gemini~") })

    world.state.processes.withLock {
      $0 = "10005 1 /usr/bin/login -flp example /bin/zsh\n20005 10005 -zsh"
    }
    await #expect(throws: SourceError.stalePrompt) {
      try await world.source.send(text: "must not reach shell", sessionID: row.id)
    }

    world.state.processes.withLock {
      $0 = "10005 1 /usr/bin/login -flp example /bin/zsh\n20005 10005 -zsh\n30099 20005 vim README.md"
    }
    await #expect(throws: SourceError.stalePrompt) {
      try await world.source.send(text: "must not reach vim", sessionID: row.id)
    }

    world.state.processes.withLock {
      $0 = """
      10005 1 /usr/bin/login -flp example /bin/zsh
      20005 10005 -zsh
      \(GeminiTestWorld.geminiPid) 20005 agy --model gemini-4-neon-xhigh --effort xhigh
      """
    }
    world.state.kernelFacts.withLock {
      $0 = KernelProcess.Facts(parent: 20005, startSeconds: 1_796_700_999, startMicros: 99)
    }
    await #expect(throws: SourceError.stalePrompt) {
      try await world.source.send(text: "must not reach reused pid", sessionID: row.id)
    }
    #expect(world.transport.writes.isEmpty)
  }

  @Test func zmxRefusesWriteIfAgySwitchedConversationOrOpenedDialog() async throws {
    let world = try GeminiTestWorld()
    defer { world.cleanup() }
    let row = try #require(try await world.source.discover().first { $0.id.hasPrefix("zmx:supa-gemini~") })

    world.state.openLocks.withLock { $0 = [GeminiTestWorld.geminiPid: [GeminiTestWorld.convB]] }
    await #expect(throws: SourceError.stalePrompt) {
      try await world.source.send(text: "must not reach new conversation", sessionID: row.id)
    }

    world.state.openLocks.withLock { $0 = [GeminiTestWorld.geminiPid: [GeminiTestWorld.convA]] }
    world.transport.finalScreen.withLock {
      $0 = "Do you want to proceed?\n❯ 1. Yes\n  2. No\nPress enter to confirm"
    }
    await #expect(throws: TerminalInputCheck.unavailable) {
      try await world.source.send(text: "must not answer dialog", sessionID: row.id)
    }
    #expect(world.transport.writes.isEmpty)
  }

  @Test func zmxFailsClosedWhenGeminiKernelFactsAreMissing() async throws {
    let world = try GeminiTestWorld()
    defer { world.cleanup() }

    // 1. Nil kernel facts at discovery strips write capabilities and refuses send as read-only.
    world.state.kernelFacts.withLock { $0 = nil }
    let readOnlyRow = try #require(try await world.source.discover().first { $0.id.hasPrefix("zmx:supa-gemini~") })
    #expect(readOnlyRow.agent == "gemini")
    #expect(!readOnlyRow.capabilities.contains(.sendText))
    #expect(!readOnlyRow.capabilities.contains(.sendKeys))
    await #expect(throws: SourceError.readOnly("The terminal agent could not be verified.")) {
      try await world.source.send(text: "must not write without kernel identity", sessionID: readOnlyRow.id)
    }
    #expect(world.transport.writes.isEmpty)

    // 2. Valid kernel facts at discovery that later vanish before write refuse as stalePrompt.
    world.state.kernelFacts.withLock {
      $0 = KernelProcess.Facts(parent: 20005, startSeconds: 1_796_700_000, startMicros: 42)
    }
    let writableRow = try #require(try await world.source.discover().first { $0.id.hasPrefix("zmx:supa-gemini~") })
    #expect(writableRow.capabilities.contains([.sendText, .sendKeys]))
    world.state.kernelFacts.withLock { $0 = nil }
    await #expect(throws: SourceError.stalePrompt) {
      try await world.source.send(text: "must not write after kernel facts vanish", sessionID: writableRow.id)
    }
    #expect(world.transport.writes.isEmpty)
  }

  @Test func tmuxDiscoversInteractiveGeminiThroughSharedEnricher() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    try GeminiTestWorld.populateFixtureFiles(in: temp)
    let lstart = GeminiTestWorld.recentLstart()
    var geminiConfig = GeminiEnricher.Configuration(baseDirectory: temp.url.appending(path: "antigravity-cli"))
    geminiConfig.openConversationIDs = { _, _, _ in [40001: [GeminiTestWorld.convA]] }

    let runner = FakeCommandRunner { request in
      switch request.executable {
      case "/fake/tmux" where request.arguments.contains("list-panes"):
        .ok("%1\t20100\tdev\t0\t0\t0\t120\t40\t1\t\(GeminiTestWorld.repoCwd)\tzsh\n")
      case "/bin/ps" where request.arguments.first == "-axo":
        .ok("20100 1 -zsh\n40001 20100 agy --model gemini-4-neon-high\n")
      case "/bin/ps" where request.arguments.first == "-o":
        .ok("40001 \(lstart)\n")
      case "/usr/sbin/lsof":
        .ok("p40001\nn\(GeminiTestWorld.repoCwd)\n")
      case "/usr/bin/git":
        CommandResult(status: 128, stdout: Data())
      default: nil
      }
    }
    let tmux = TmuxSource(
      configuration: .init(tmuxPath: "/fake/tmux", sockets: { ["/tmp/tmux-test/default"] }),
      runner: runner,
      claude: ClaudeCodeEnricher(
        configuration: .init(baseDirectory: temp.url.appending(path: "claude"), claudeExecutable: nil),
        runner: runner
      ),
      codex: CodexEnricher(configuration: .init(baseDirectory: temp.url.appending(path: "codex"))),
      gemini: GeminiEnricher(configuration: geminiConfig),
      worktrees: WorktreeResolver(runner: runner)
    )
    let row = try #require(try await tmux.discover().first)
    #expect(row.agent == "gemini" && row.agentSessionID == GeminiTestWorld.convA)
    #expect(row.capabilities.contains([.readTranscript, .sendText, .sendKeys, .readScreen]))
    #expect(try await tmux.transcript(sessionID: row.id, limit: 10).count == 5)
  }

  @Test func plainTerminalDiscoversInteractiveGeminiAndExcludesPrintMode() async throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    try GeminiTestWorld.populateFixtureFiles(in: temp)
    let lstart = GeminiTestWorld.recentLstart()
    var geminiConfig = GeminiEnricher.Configuration(baseDirectory: temp.url.appending(path: "antigravity-cli"))
    geminiConfig.openConversationIDs = { _, _, _ in [40002: [GeminiTestWorld.convA]] }

    let runner = FakeCommandRunner { request in
      switch request.executable {
      case "/bin/ps" where request.arguments.first == "-axo":
        .ok("""
        500 1 /Applications/Ghostty.app/Contents/MacOS/ghostty
        20200 500 ttys001 -zsh
        40002 20200 ttys001 agy
        40003 20200 ttys001 agy -p quick
        """)
      case "/bin/ps" where request.arguments.first == "-o":
        .ok("40002 \(lstart)\n")
      case "/usr/sbin/lsof":
        .ok("p40002\nn\(GeminiTestWorld.repoCwd)\n")
      case "/usr/bin/git":
        CommandResult(status: 128, stdout: Data())
      default: nil
      }
    }
    let plain = PlainTerminalSource(
      runner: runner,
      claude: ClaudeCodeEnricher(
        configuration: .init(baseDirectory: temp.url.appending(path: "claude"), claudeExecutable: nil),
        runner: runner
      ),
      codex: CodexEnricher(configuration: .init(baseDirectory: temp.url.appending(path: "codex"))),
      gemini: GeminiEnricher(configuration: geminiConfig),
      worktrees: WorktreeResolver(runner: runner)
    )
    let sessions = try await plain.discover()
    #expect(sessions.count == 1)
    let row = try #require(sessions.first)
    #expect(row.agent == "gemini" && row.agentSessionID == GeminiTestWorld.convA)
    #expect(row.capabilities == [.readTranscript])
    #expect(try await plain.transcript(sessionID: row.id, limit: 10).count == 5)
  }
}
