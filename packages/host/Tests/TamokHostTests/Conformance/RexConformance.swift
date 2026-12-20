import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Superlogical Rex under `AdapterConformanceTests` against scrubbed `Fixtures/rex/` output.
enum RexConformance {
  static let rex = "/fake/rex"

  static let processes = """
  50000 1 ?? rex-server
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
    let list = try Fixture.text("rex/ls.json")
    let ttyProcesses = processes
    let plainProcesses = processesWithoutTTY
    let runner = FakeCommandRunner { request in
      if request.executable == rex {
        switch verb(request) {
        case "ls": return .ok(list)
        case "capture": return .ok(screen)
        case "send", "send-key": return .ok("")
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
      source: makeSource(home: home, runner: runner),
      expected: [
        ExpectedSession(
          id: "rex:blk_claude01", agent: "claude", state: claude.state, statusSource: claude.statusSource,
          target: "blk_claude01", capabilities: [.readScreen, .sendText, .sendKeys, .readTranscript]
        ),
        ExpectedSession(
          id: "rex:blk_codex02", agent: "codex", state: codex.state, statusSource: codex.statusSource,
          target: "blk_codex02", capabilities: [.readScreen, .sendText, .sendKeys, .readTranscript]
        ),
        ExpectedSession(
          id: "rex:blk_shell03", agent: "shell", state: .idle, statusSource: .heuristic,
          target: "blk_shell03", capabilities: [.readScreen, .sendText, .sendKeys]
        ),
      ],
      received: { received(runner) },
      calls: { calls(runner) },
      probesWhenNotRunning: [],
      cleanup: { home.cleanup() }
    )
    return (world, runner)
  }

  static func notRunning() async throws -> ConformanceWorld {
    let home = try AgentHome.make()
    let refusal = try Fixture.data("rex/not-running.txt")
    let runner = FakeCommandRunner { request in
      if request.executable == rex {
        return CommandResult(status: 1, stdout: Data(), stderr: refusal)
      }
      return home.respondCommon(request)
    }
    return ConformanceWorld(
      source: makeSource(home: home, runner: runner),
      expected: [],
      received: { received(runner) },
      calls: { calls(runner) },
      probesWhenNotRunning: ["rex block"],
      cleanup: { home.cleanup() }
    )
  }

  static func makeSource(home: AgentHome, runner: FakeCommandRunner) -> RexSource {
    RexSource(
      configuration: .init(rexPath: rex, enterDelay: .milliseconds(1)),
      runner: runner, claude: home.claude(runner: runner), codex: home.codex(),
      worktrees: WorktreeResolver(runner: runner)
    )
  }

  static func verb(_ request: CommandRequest) -> String {
    let args = request.arguments.drop { $0.hasPrefix("--") }
    if args.first == "block", args.dropFirst().first == "ls" {
      return "ls"
    }
    return args.first ?? ""
  }

  static func calls(_ runner: FakeCommandRunner) -> [String] {
    runner.requests.map { request in
      let tool = (request.executable as NSString).lastPathComponent
      let sub = request.arguments.first { !$0.hasPrefix("--") } ?? ""
      return "\(tool) \(sub)"
    }
  }

  static func received(_ runner: FakeCommandRunner) -> [PtyWrite] {
    runner.requests.compactMap { request -> PtyWrite? in
      guard request.executable == rex else { return nil }
      let args = request.arguments
      guard let blockIndex = args.firstIndex(of: "--block"), blockIndex + 1 < args.count else { return nil }
      let target = args[blockIndex + 1]
      switch verb(request) {
      case "send":
        let bytes = request.stdin.flatMap { String(bytes: $0, encoding: .utf8) } ?? ""
        return PtyWrite(target: target, bytes: bytes)
      case "send-key":
        guard let sep = args.firstIndex(of: "--"), sep + 1 < args.count,
              let key = TerminalKey.allCases.first(where: { RexCLI.keyName($0) == args[sep + 1] })
        else { return nil }
        return PtyWrite(target: target, bytes: CanonicalKeys.bytes(key))
      default:
        return nil
      }
    }
  }
}
