import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// tmux under the conformance suite. `list-panes` is recorded from a real tmux 3.8 server (scrubbed:
/// `Fixtures/real/tmux/list-panes.txt`, docs/versions/2026-11-28-tmux-cli.md). Decoding what reached the pane
/// follows tmux's source, and `TmuxIntegrationTests` checks the same bytes against a real server:
/// `paste-buffer -p` brackets the buffer when the program asked for bracketed paste (agent TUIs and zsh do),
/// `-r` keeps LF, `send-keys -l` is literal, key names map through `key-string.c` and `input-keys.c` (legacy
/// encoding, normal cursor mode).
enum TmuxConformance {
  static let tmux = "/fake/tmux"
  static let socket = "/private/tmp/tmux-501/default"

  /// The pane processes are the shells (tmux starts the shell itself, no `login` in between).
  static let processes = """
  20001 1 -zsh
  30001 20001 claude
  20002 1 -zsh
  30002 20002 codex
  20003 1 -zsh
  """

  static func running(screen: String) async throws -> ConformanceWorld {
    try await runningWithRunner(screen: screen).world
  }

  static func runningWithRunner(screen: String) async throws -> (world: ConformanceWorld, runner: FakeCommandRunner) {
    let home = try AgentHome.make()
    let list = try Fixture.text("real/tmux/list-panes.txt")
    let runner = FakeCommandRunner { request in
      if request.executable == tmux {
        switch verb(request) {
        case "list-panes": return .ok(list)
        case "capture-pane": return .ok(screen)
        case "load-buffer", "paste-buffer", "send-keys", "delete-buffer", "if-shell": return .ok("")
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
      source: makeSource(home: home, runner: runner, sockets: [socket]),
      expected: [
        ExpectedSession(
          id: "tmux:default:%0", agent: "claude", state: claude.state, statusSource: claude.statusSource,
          target: "%0", capabilities: [.readScreen, .sendText, .sendKeys, .readTranscript]
        ),
        ExpectedSession(
          id: "tmux:default:%1", agent: "codex", state: codex.state, statusSource: codex.statusSource,
          target: "%1", capabilities: [.readScreen, .sendText, .sendKeys, .readTranscript]
        ),
        ExpectedSession(
          id: "tmux:default:%2", agent: "shell", state: .idle, statusSource: .heuristic,
          target: "%2", capabilities: [.readScreen, .sendText, .sendKeys]
        ),
      ],
      received: { received(runner) },
      calls: { calls(runner) },
      probesWhenNotRunning: [],
      cleanup: { home.cleanup() }
    )
    return (world, runner)
  }

  /// A socket file is left over but no server answers: `list-panes` fails with "no server running" and
  /// exits 1. `list-panes` has no `CMD_STARTSERVER` flag, so it never starts one.
  static func notRunning() async throws -> ConformanceWorld {
    let home = try AgentHome.make()
    let runner = FakeCommandRunner { request in
      if request.executable == tmux {
        return CommandResult(status: 1, stdout: Data(), stderr: Data("no server running on \(socket)\n".utf8))
      }
      return home.respondCommon(request)
    }
    return ConformanceWorld(
      source: makeSource(home: home, runner: runner, sockets: [socket]),
      expected: [],
      received: { received(runner) },
      calls: { calls(runner) },
      probesWhenNotRunning: ["tmux list-panes"],
      cleanup: { home.cleanup() }
    )
  }

  static func makeSource(
    home: AgentHome, runner: FakeCommandRunner, sockets: [String], includeShellSessions: Bool = true
  ) -> TmuxSource {
    var config = TmuxSource.Configuration(
      tmuxPath: tmux, sockets: { sockets }, includeShellSessions: includeShellSessions, enterDelay: .milliseconds(1)
    )
    config.broadcastProcess = AgentHome.broadcastProcess
    return TmuxSource(
      configuration: config,
      runner: runner, claude: home.claude(runner: runner), codex: home.codex(),
      worktrees: WorktreeResolver(runner: runner)
    )
  }

  /// `tmux -S <socket> <verb> …`
  static func verb(_ request: CommandRequest) -> String {
    request.arguments.count > 2 && request.arguments[0] == "-S" ? request.arguments[2] : ""
  }

  static func calls(_ runner: FakeCommandRunner) -> [String] {
    runner.requests.map { request in
      let tool = (request.executable as NSString).lastPathComponent
      return tool == "tmux" ? "tmux \(verb(request))" : "\(tool) \(request.arguments.first ?? "")"
    }
  }

  static func value(_ flag: String, in args: [String]) -> String? {
    args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
  }

  // Replays the recorded tmux commands against a model of tmux's buffers and panes.
  // swiftlint:disable:next cyclomatic_complexity
  static func received(_ runner: FakeCommandRunner) -> [PtyWrite] {
    var buffers: [String: String] = [:]
    var writes: [PtyWrite] = []
    for request in runner.requests where request.executable == tmux {
      let args = Array(request.arguments.dropFirst(3))
      switch verb(request) {
      case "load-buffer":
        // `load-buffer -b <name> -`: the contents come from stdin.
        if let name = value("-b", in: args), args.last == "-" {
          buffers[name] = lossyUTF8(request.stdin ?? Data())
        }
      case "paste-buffer":
        guard let name = value("-b", in: args), let target = value("-t", in: args), let buffer = buffers[name]
        else { continue }
        let text = args.contains("-r") ? buffer : buffer.replacingOccurrences(of: "\n", with: "\r")
        writes.append(PtyWrite(target: target, bytes: args.contains("-p") ? CanonicalKeys.bracketed(text) : text))
        if args.contains("-d") {
          buffers[name] = nil
        }
      case "delete-buffer":
        if let name = value("-b", in: args) {
          buffers[name] = nil
        }
      case "send-keys":
        guard let target = value("-t", in: args) else { continue }
        let rest = args.drop { $0 != target }.dropFirst()
        if rest.first == "-l" {
          writes.append(PtyWrite(target: target, bytes: rest.dropFirst().joined()))
        } else {
          writes.append(PtyWrite(target: target, bytes: rest.map(keyBytes).joined()))
        }
      default:
        continue
      }
    }
    return writes
  }

  static let namedKeys: [String: String] = [
    "Enter": "\r", "Escape": "\u{1B}", "Tab": "\t", "BTab": "\u{1B}[Z", "BSpace": "\u{7F}",
    "Up": "\u{1B}[A", "Down": "\u{1B}[B", "Right": "\u{1B}[C", "Left": "\u{1B}[D",
  ]

  /// tmux 3.8 key names (`key-string.c`) to the bytes `input-keys.c` writes in legacy mode.
  static func keyBytes(_ name: String) -> String {
    if let bytes = namedKeys[name] {
      return bytes
    }
    if name.hasPrefix("C-"), name.count == 3, let letter = name.unicodeScalars.last, ("a" ... "z").contains(letter) {
      return String(UnicodeScalar(UInt8(letter.value - 0x60)))
    }
    return "<unknown tmux key \(name)>"
  }
}
