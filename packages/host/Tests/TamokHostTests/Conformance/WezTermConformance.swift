import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// WezTerm under the conformance suite, on `list --format json` recorded from a WezTerm 20240203 mux server
/// (scrubbed: `Fixtures/real/wezterm/list.json`, docs/versions/2026-11-28-wezterm-cli.md). Decoding what reached
/// the pane follows what the real tool did in `WezTermIntegrationTests`: `send-text` is a paste that WezTerm
/// brackets when the program asked for bracketed paste (LF kept), `send-text --no-paste` writes stdin as is.
enum WezTermConformance {
  static let wezterm = "/fake/wezterm"
  static let socket = "/Users/example/.local/share/wezterm/sock"

  /// The mux server starts a login shell per pane; Claude and Codex run in theirs.
  static let processes = """
  50000 1 ?? wezterm-mux-server --daemonize
  20003 50000 ttys050 -zsh
  20001 50000 ttys058 -zsh
  30001 20001 ttys058 claude
  20002 50000 ttys060 -zsh
  30002 20002 ttys060 codex
  """

  static var processesWithoutTTY: String {
    PlainTerminalParsers.processes(processes).map { "\($0.pid) \($0.ppid) \($0.command)" }.joined(separator: "\n")
  }

  static func running(screen: String) async throws -> ConformanceWorld {
    try await runningWithRunner(screen: screen).world
  }

  static func runningWithRunner(screen: String) async throws -> (world: ConformanceWorld, runner: FakeCommandRunner) {
    let home = try AgentHome.make()
    let list = try Fixture.text("real/wezterm/list.json")
    let ttyProcesses = processes
    let plainProcesses = processesWithoutTTY
    let runner = FakeCommandRunner { request in
      if request.executable == wezterm {
        switch verb(request) {
        case "list": return .ok(list)
        case "get-text": return .ok(screen)
        case "send-text": return .ok("")
        default: return nil
        }
      }
      if request.executable == "/bin/ps", request.arguments.first == "-axo" {
        return .ok(request.arguments[1].contains("tty") ? ttyProcesses : plainProcesses)
      }
      return home.respondCommon(request)
    }
    let states = await home.enricherStates()
    let claude = try #require(states.claude)
    let codex = try #require(states.codex)
    let world = ConformanceWorld(
      source: makeSource(home: home, runner: runner, sockets: [socket]),
      expected: [
        ExpectedSession(
          id: "wezterm:sock:1", agent: "claude", state: claude.state, statusSource: claude.statusSource,
          target: "1", capabilities: [.readScreen, .sendText, .sendKeys, .readTranscript]
        ),
        ExpectedSession(
          id: "wezterm:sock:2", agent: "codex", state: codex.state, statusSource: codex.statusSource,
          target: "2", capabilities: [.readScreen, .sendText, .sendKeys, .readTranscript]
        ),
        ExpectedSession(
          id: "wezterm:sock:0", agent: "shell", state: .idle, statusSource: .heuristic,
          target: "0", capabilities: [.readScreen, .sendText, .sendKeys]
        ),
      ],
      received: { received(runner) },
      calls: { calls(runner) },
      probesWhenNotRunning: [],
      cleanup: { home.cleanup() }
    )
    return (world, runner)
  }

  /// A socket file is left over but nothing listens: `list` fails to connect and exits 1 (recorded), and with
  /// `--no-auto-start` it starts nothing.
  static func notRunning() async throws -> ConformanceWorld {
    let home = try AgentHome.make()
    let refusal = try Fixture.data("real/wezterm/not-running.txt")
    let runner = FakeCommandRunner { request in
      if request.executable == wezterm {
        return CommandResult(status: 1, stdout: Data(), stderr: refusal)
      }
      return home.respondCommon(request)
    }
    return ConformanceWorld(
      source: makeSource(home: home, runner: runner, sockets: [socket]),
      expected: [],
      received: { received(runner) },
      calls: { calls(runner) },
      probesWhenNotRunning: ["wezterm list"],
      cleanup: { home.cleanup() }
    )
  }

  static func makeSource(home: AgentHome, runner: FakeCommandRunner, sockets: [String]) -> WezTermSource {
    WezTermSource(
      configuration: .init(weztermPath: wezterm, sockets: { sockets }, enterDelay: .milliseconds(1)),
      runner: runner, claude: home.claude(runner: runner), codex: home.codex(),
      worktrees: WorktreeResolver(runner: runner)
    )
  }

  /// `wezterm cli --no-auto-start <verb> …`
  static func verb(_ request: CommandRequest) -> String {
    let args = request.arguments
    return args.count > 2 && args[0] == "cli" && args[1] == "--no-auto-start" ? args[2] : ""
  }

  static func calls(_ runner: FakeCommandRunner) -> [String] {
    runner.requests.map { request in
      let tool = (request.executable as NSString).lastPathComponent
      return tool == "wezterm" ? "wezterm \(verb(request))" : "\(tool) \(request.arguments.first ?? "")"
    }
  }

  static func received(_ runner: FakeCommandRunner) -> [PtyWrite] {
    runner.requests.compactMap { request -> PtyWrite? in
      guard request.executable == wezterm, verb(request) == "send-text",
            let target = TmuxConformance.value("--pane-id", in: request.arguments)
      else { return nil }
      let text = lossyUTF8(request.stdin ?? Data())
      let raw = request.arguments.contains("--no-paste")
      return PtyWrite(target: target, bytes: raw ? text : CanonicalKeys.bracketed(text))
    }
  }
}
