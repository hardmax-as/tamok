import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Hook-only sessions under the conformance suite: Claude Code and Codex running in a plain terminal window
/// (Ghostty, Terminal, an editor's terminal …) that no multiplexer adapter knows. Found through the process
/// table (`ps -axo pid=,ppid=,tty=,command=`) and the agents' own session files; read and approve only.
enum PlainTerminalConformance {
  /// - 30001 Claude in a Ghostty window and 30002 Codex in Terminal: hook-only sessions.
  /// - 30003 a helper `codex` under that Codex: part of it, not a session.
  /// - 30004 Claude inside a zmx session: the zmx adapter's, not listed here.
  /// - 30005 `claude -p` with no terminal, 30006 a background Claude session: not interactive.
  static let processes = """
    500     1 ??       /Applications/Ghostty.app/Contents/MacOS/ghostty
    501   500 ttys001  /usr/bin/login -flp example /bin/zsh
    502   501 ttys001  -zsh
  30001   502 ttys001  claude --model opus
    600     1 ??       /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal
    601   600 ttys002  login -pf example
    602   601 ttys002  -zsh
  30002   602 ttys002  codex
  30003 30002 ttys002  /opt/homebrew/lib/node_modules/@openai/codex/bin/codex sandbox
    700     1 ??       /Applications/supacode.app/Contents/Resources/zmx/zmx attach supa-1
    701   700 ttys003  /usr/bin/login -flp example /bin/zsh
    702   701 ttys003  -zsh
  30004   702 ttys003  claude
  30005     1 ??       claude -p summarise
    800   500 ttys004  /usr/bin/login -flp example /bin/zsh
    801   800 ttys004  -zsh
  30006   801 ttys004  claude --bg
  """

  static var otherSessions: [[String: Any]] {
    [
      [
        "pid": 30004,
        "sessionId": "44444444-0000-4000-8000-000000000004",
        "cwd": "/Users/example/zmx-repo",
        "kind": "interactive",
        "status": "idle",
      ],
      [
        "pid": 30005,
        "sessionId": "55555555-0000-4000-8000-000000000005",
        "cwd": "/Users/example/p",
        "kind": "interactive",
        "status": "busy",
      ],
      [
        "pid": 30006,
        "sessionId": "66666666-0000-4000-8000-000000000006",
        "cwd": "/Users/example/bg",
        "kind": "background",
        "status": "busy",
      ],
    ]
  }

  static func running(screen _: String) async throws -> ConformanceWorld {
    try await runningWithRunner().world
  }

  static func runningWithRunner() async throws -> (world: ConformanceWorld, runner: FakeCommandRunner) {
    let home = try AgentHome.make(extraClaudeSessions: otherSessions)
    let runner = FakeCommandRunner { request in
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
          id: AgentHome.sessionID, agent: "claude", state: claude.state, statusSource: claude.statusSource,
          target: "", capabilities: [.readTranscript]
        ),
        ExpectedSession(
          id: AgentHome.threadID, agent: "codex", state: codex.state, statusSource: codex.statusSource,
          target: "", capabilities: [.readTranscript]
        ),
      ],
      received: { [] },
      calls: { ZmxConformance.calls(runner) },
      probesWhenNotRunning: [],
      cleanup: { home.cleanup() }
    )
    return (world, runner)
  }

  /// No agent runs outside a multiplexer: one `ps` and nothing else (not even `claude agents --json`).
  static func notRunning() async throws -> ConformanceWorld {
    let home = try AgentHome.make(extraClaudeSessions: otherSessions)
    let runner = FakeCommandRunner { request in
      if request.executable == "/bin/ps", request.arguments.first == "-axo" {
        return .ok(processes.split(separator: "\n").filter { !$0.contains("3000") }.joined(separator: "\n"))
      }
      return home.respondCommon(request)
    }
    return ConformanceWorld(
      source: makeSource(home: home, runner: runner),
      expected: [],
      received: { [] },
      calls: { ZmxConformance.calls(runner) },
      probesWhenNotRunning: ["ps -axo"],
      cleanup: { home.cleanup() }
    )
  }

  static func makeSource(home: AgentHome, runner: FakeCommandRunner) -> PlainTerminalSource {
    PlainTerminalSource(
      runner: runner, claude: home.claude(runner: runner), codex: home.codex(),
      worktrees: WorktreeResolver(runner: runner)
    )
  }
}
