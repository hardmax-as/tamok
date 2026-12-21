import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct KimiProcessTests {
  /// Flags and commands from `apps/kimi-code/src/cli/commands.ts`.
  @Test func recognizesTheTUIBeforeAndAfterItRenamesItself() {
    for command in [
      "kimi", "/Users/dev/.kimi-code/bin/kimi --continue", "kimi -r \(KimiWorld.session)", "kimi -S", "kimi --yolo",
      "kimi -m kimi-code/k3 --plan", "kimi --model web", "kimi --add-dir export",
      "node /opt/homebrew/bin/kimi -c", "bun /Users/dev/.bun/bin/kimi",
      "node --no-warnings /usr/local/lib/node_modules/@moonshot-ai/kimi-code/dist/main.mjs --auto",
      // `process.title = "kimi-code"` replaces argv and is cut to its old length.
      "kimi-code", "kimi-code      ", "kimi-co",
    ] {
      #expect(AgentProcessFinder.agent(of: command) == .kimi, "\(command)")
    }
  }

  @Test func ignoresCommandsThatAreNotTheTUI() {
    for command in [
      "kimi -p hello", "kimi --prompt hello", "kimi --prompt=hello", "kimi --print", "kimi --version", "kimi -V",
      "kimi --help", "kimi acp", "kimi web", "kimi -m kimi-code/k3 web", "kimi login", "kimi upgrade",
      "kimi session list", "kimi __plugin_run_node /tmp/entry.mjs", "node /opt/homebrew/bin/kimi acp",
      "node /opt/homebrew/bin/other kimi", "kimi-codex", "kim", "kimi-cli", "vim kimi",
    ] {
      #expect(AgentProcessFinder.agent(of: command) != .kimi, "\(command)")
    }
  }

  /// `ps` shows `kimi-code` for `kimi web` too. Only the TUI puts its terminal in raw mode.
  @Test func aKimiProcessOutsideRawModeIsNotAnAgent() {
    let table = ProcessTable(psOutput: "10 1 -zsh\n\(KimiWorld.pid) 10 kimi-code\n")
    func match(_ interactive: Bool?) -> AgentProcessMatch {
      AgentProcessFinder.find(root: 10, in: table, foreground: { _, _ in true }, kimiTerminal: { _ in interactive })
    }
    #expect(match(true).agent == .kimi)
    #expect(match(nil).agent == .kimi)
    #expect(match(false).agent == nil && match(false).resolvedAgentName == nil)
  }

  @Test(
    .enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/python3")),
    arguments: [("raw", true), ("line", false)]
  )
  func readsTheTerminalModeOfARealProcess(mode: String, interactive: Bool) throws {
    let process = Process()
    let input = Pipe()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    process.arguments = [Fixture.url("kimi-terminal.py").path, mode]
    process.standardInput = input
    process.standardOutput = output
    try process.run()
    defer {
      try? input.fileHandleForWriting.close()
      process.waitUntilExit()
    }
    let line = try #require(String(data: output.fileHandleForReading.availableData, encoding: .utf8))
    let pid = try #require(Int32(line.trimmingCharacters(in: .whitespacesAndNewlines)))
    #expect(KimiTerminal.isInteractive(pid) == interactive)
    // Once seen as the TUI it stays the TUI, also behind an external editor.
    try input.fileHandleForWriting.write(contentsOf: Data("l".utf8))
    #expect(String(data: output.fileHandleForReading.availableData, encoding: .utf8) == "line\n")
    #expect(KimiTerminal.isInteractive(pid) == interactive)
    #expect(KimiTerminal.isInteractive(KimiWorld.pid) == nil)
  }

  /// Kimi starts its new version as a child after an update; a plugin helper is a child too.
  @Test func aProcessIncludesTheChildItRunsAs() throws {
    let table = ProcessTable(psOutput: """
    10 1 -zsh
    \(KimiWorld.pid) 10 kimi-code
    \(KimiWorld.pid + 1) \(KimiWorld.pid) /Users/dev/.kimi-code/bin/kimi -c
    \(KimiWorld.pid + 2) \(KimiWorld.pid) node server.js
    """)
    let match = AgentProcessMatch(shellPid: 10, foregroundPid: KimiWorld.pid, agent: .kimi)
    let process = try #require(KimiProcess(
      match: match, table: table, cwd: "/work", reported: [KimiWorld.pid + 1: KimiWorld.session]
    ))
    #expect(process.pids == [KimiWorld.pid, KimiWorld.pid + 1])
    #expect(process.reportedSession == KimiWorld.session)
  }

  @Test func onlyKimisOwnResumeCommandNamesASession() {
    #expect(KimiParsers.resumedSession(["kimi", "-r", KimiWorld.session]) == KimiWorld.session)
    for argv in [
      ["kimi"], ["kimi", "-r"], ["codex", "-r", KimiWorld.session], ["kimi", "-r", "session_../../x"],
      ["kimi", "-r", KimiWorld.session, "--yolo"], ["kimi", "-r", "2ce610f7"],
    ] {
      #expect(KimiParsers.resumedSession(argv) == nil, "\(argv)")
    }
  }

  @Test func aPlainTerminalShowsKimiWithItsSession() async throws {
    let world = try KimiWorld()
    try world.lock()
    let pid = KimiWorld.pid
    let runner = FakeCommandRunner { request in
      switch request.executable {
      case "/bin/ps" where request.arguments.first == "-axo":
        .ok("500 1 ?? /Applications/Ghostty.app/Contents/MacOS/ghostty\n600 500 ttys001 -zsh\n"
          + "\(pid) 600 ttys001 kimi-code\n")
      case "/usr/sbin/lsof": .ok("p\(pid)\nn\(KimiWorld.folder)\n")
      default: nil
      }
    }
    let plain = PlainTerminalSource(
      runner: runner,
      claude: ClaudeCodeEnricher(
        configuration: .init(baseDirectory: world.temp.url.appending(path: "claude"), claudeExecutable: nil),
        runner: runner
      ),
      codex: CodexEnricher(configuration: .init(baseDirectory: world.temp.url.appending(path: "codex"))),
      kimi: world.enricher(),
      worktrees: WorktreeResolver(runner: runner)
    )
    let row = try #require(try await plain.discover().first)
    #expect(row.agent == "kimi" && row.agentSessionID == KimiWorld.session)
    #expect(row.title == "Fix the login redirect" && row.model == SessionModel(name: "k3", effort: "high"))
    #expect(row.capabilities == [.readTranscript])
    #expect(try await plain.transcript(sessionID: row.id, limit: 10).count == 5)
  }
}
