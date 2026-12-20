import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Zellij under the conformance suite, on output recorded from Zellij 0.46.1 (scrubbed: `Fixtures/real/zellij`,
/// docs/versions/2026-11-28-zellij-action.md). Decoding what reached the pane follows what the real tool did in
/// `ZellijIntegrationTests`: `action paste` brackets the text when the program asked for bracketed paste and
/// keeps LF, `write-chars` writes the characters as they are, and `send-keys` names map to legacy bytes.
enum ZellijConformance {
  static let zellij = "/fake/zellij"

  /// One server per session; the Claude pane runs a shell with Claude in it, the Codex pane was started with
  /// `zellij run -- codex`, the scratch pane is an idle shell.
  static let processes = """
  40001 1 /opt/homebrew/bin/zellij --server /var/folders/xx/T/zellij-501/contract_version_1/0a1b2c3d4e5f
  40002 1 /opt/homebrew/bin/zellij --server /var/folders/xx/T/zellij-501/contract_version_1/6a7b8c9d0e1f
  20001 40001 /bin/zsh
  30001 20001 claude
  30002 40001 codex
  20003 40002 /bin/zsh
  """

  static func running(screen: String) async throws -> ConformanceWorld {
    try await runningWithRunner(screen: screen).world
  }

  static func runningWithRunner(screen: String) async throws -> (world: ConformanceWorld, runner: FakeCommandRunner) {
    let home = try AgentHome.make()
    let sessions = try Fixture.text("real/zellij/list-sessions.txt")
    let work = try Fixture.text("real/zellij/work-list-panes.json")
    let scratch = try Fixture.text("real/zellij/scratch-list-panes.json")
    let runner = FakeCommandRunner { request in
      if request.executable == zellij {
        switch verb(request) {
        case "list-sessions": return .ok(sessions)
        case "list-panes": return .ok(session(request) == "work" ? work : scratch)
        case "dump-screen": return .ok(screen)
        case "paste", "write-chars", "send-keys": return .ok("")
        default: return nil
        }
      }
      if request.executable == "/bin/ps", request.arguments.first == "-axo" {
        return .ok(processes)
      }
      return home.respondCommon(request)
    }
    let states = await home.enricherStates()
    let claude = try #require(states.claude)
    let codex = try #require(states.codex)
    let world = ConformanceWorld(
      source: makeSource(home: home, runner: runner),
      expected: [
        ExpectedSession(
          id: "zellij:work:terminal_0", agent: "claude", state: claude.state, statusSource: claude.statusSource,
          target: "work:terminal_0", capabilities: [.readScreen, .sendKeys, .readTranscript]
        ),
        ExpectedSession(
          id: "zellij:work:terminal_1", agent: "codex", state: codex.state, statusSource: codex.statusSource,
          target: "work:terminal_1", capabilities: [.readScreen, .sendKeys, .readTranscript]
        ),
        ExpectedSession(
          id: "zellij:scratch:terminal_0", agent: "shell", state: .idle, statusSource: .heuristic,
          target: "scratch:terminal_0", capabilities: [.readScreen, .sendKeys]
        ),
      ],
      received: { received(runner) },
      calls: { calls(runner) },
      probesWhenNotRunning: [],
      cleanup: { home.cleanup() }
    )
    return (world, runner)
  }

  /// Installed, no session: `list-sessions` prints "No active zellij sessions found." and exits 1 (recorded).
  static func notRunning() async throws -> ConformanceWorld {
    let home = try AgentHome.make()
    let runner = FakeCommandRunner { request in
      if request.executable == zellij {
        return CommandResult(status: 1, stdout: Data("No active zellij sessions found.\n".utf8))
      }
      return home.respondCommon(request)
    }
    return ConformanceWorld(
      source: makeSource(home: home, runner: runner),
      expected: [],
      received: { received(runner) },
      calls: { calls(runner) },
      probesWhenNotRunning: ["zellij list-sessions"],
      cleanup: { home.cleanup() }
    )
  }

  static func makeSource(home: AgentHome, runner: FakeCommandRunner) -> ZellijSource {
    ZellijSource(
      configuration: .init(zellijPath: zellij, enterDelay: .milliseconds(1)),
      runner: runner, claude: home.claude(runner: runner), codex: home.codex(),
      worktrees: WorktreeResolver(runner: runner)
    )
  }

  /// `zellij list-sessions …` or `zellij --session <name> action <verb> …`.
  static func verb(_ request: CommandRequest) -> String {
    let args = request.arguments
    if args.first == "--session", args.count > 3, args[2] == "action" {
      return args[3]
    }
    return args.first ?? ""
  }

  static func session(_ request: CommandRequest) -> String? {
    request.arguments.first == "--session" ? request.arguments[1] : nil
  }

  static func calls(_ runner: FakeCommandRunner) -> [String] {
    runner.requests.map { request in
      let tool = (request.executable as NSString).lastPathComponent
      return tool == "zellij" ? "zellij \(verb(request))" : "\(tool) \(request.arguments.first ?? "")"
    }
  }

  /// The positional arguments after `--`.
  static func positional(_ args: [String]) -> [String] {
    args.firstIndex(of: "--").map { Array(args[($0 + 1)...]) } ?? []
  }

  static func received(_ runner: FakeCommandRunner) -> [PtyWrite] {
    runner.requests.compactMap { request -> PtyWrite? in
      guard request.executable == zellij, let session = session(request) else { return nil }
      let args = request.arguments
      guard let pane = TmuxConformance.value("--pane-id", in: args) else { return nil }
      let target = "\(session):\(pane)"
      let rest = positional(args)
      switch verb(request) {
      case "paste": return PtyWrite(target: target, bytes: CanonicalKeys.bracketed(rest.joined()))
      case "write-chars": return PtyWrite(target: target, bytes: rest.joined())
      case "send-keys": return PtyWrite(target: target, bytes: rest.map(keyBytes).joined())
      default: return nil
      }
    }
  }

  static let namedKeys: [String: String] = [
    "Enter": "\r", "Esc": "\u{1B}", "Tab": "\t", "Shift Tab": "\u{1B}[Z", "Backspace": "\u{7F}",
    "Up": "\u{1B}[A", "Down": "\u{1B}[B", "Right": "\u{1B}[C", "Left": "\u{1B}[D",
  ]

  /// Zellij 0.46.1 key names to the bytes the real tool wrote (recorded in `ZellijIntegrationTests`).
  static func keyBytes(_ name: String) -> String {
    if let bytes = namedKeys[name] {
      return bytes
    }
    if name.hasPrefix("Ctrl "), name.count == 6, let letter = name.unicodeScalars.last, ("a" ... "z").contains(letter) {
      return String(UnicodeScalar(UInt8(letter.value - 0x60)))
    }
    return "<unknown zellij key \(name)>"
  }
}
