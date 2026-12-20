import Foundation
@testable import TamokHost
import TamokProtocol

/// A fake `~/.claude` and `~/.codex` with one live Claude session (pid 30001) and one Codex rollout
/// (pid 30002), shared by every adapter's conformance world. Built from the real (scrubbed) fixtures.
struct AgentHome {
  static func broadcastProcess(_ pid: Int32, terminalPID: Int32) -> BroadcastProcess? {
    guard pid == claudePid || pid == codexPid else { return nil }
    return BroadcastProcess(
      pid: pid,
      image: pid == claudePid ? "/fixture/claude" : "/fixture/codex",
      terminalPID: terminalPID,
      device: 1,
      seconds: 1,
      micros: 0,
      agent: pid == claudePid ? .claude : .codex
    )
  }

  static let claudePid: Int32 = 30001
  static let codexPid: Int32 = 30002
  static let sessionID = "11111111-2222-4333-8444-555555555555"
  static let threadID = "019d0000-0000-7000-8000-00000000000a"
  static let claudeCwd = "/Users/example/claude-repo/.claude/worktrees/agent-1"
  static let codexCwd = "/Users/example/codex-repo"
  static let shellCwd = "/Users/example/plain"
  static let claudeExecutable = "/fake/claude"

  let temp: TempDirectory
  /// `ps -o lstart` text for the Codex process start (ten minutes ago).
  let lstart: String

  var claudeDirectory: URL {
    temp.url.appending(path: "claude")
  }

  var codexDirectory: URL {
    temp.url.appending(path: "codex")
  }

  /// `claudeTranscript` replaces the real transcript fixture; `extraClaudeSessions` adds state files.
  static func make(claudeTranscript: String? = nil, extraClaudeSessions: [[String: Any]] = []) throws -> AgentHome {
    let temp = try TempDirectory()
    let start = Date().addingTimeInterval(-600)
    let claudeSession: [String: Any] = [
      "pid": Int(claudePid), "sessionId": sessionID, "cwd": claudeCwd, "kind": "interactive",
      "status": "busy", "name": "n", "statusUpdatedAt": 1_795_800_100_000,
    ]
    _ = try temp.write("claude/sessions/\(claudePid).json", JSONTest.data(claudeSession))
    for extra in extraClaudeSessions {
      let pid = extra["pid"] as? Int ?? 0
      _ = try temp.write("claude/sessions/\(pid).json", JSONTest.data(extra))
    }
    let slug = ClaudeParsers.projectSlug(cwd: claudeCwd)
    _ = try temp.write(
      "claude/projects/\(slug)/\(sessionID).jsonl",
      claudeTranscript ?? Fixture.text("real/claude/transcript.jsonl")
    )
    var rollout = try Fixture.text("real/codex/rollout.jsonl").split(separator: "\n").map(String.init)
    rollout[0] = JSONTest.line(["type": "session_meta", "payload": [
      "id": threadID, "cwd": codexCwd, "timestamp": "2026-11-27T10:00:00Z",
    ]])
    _ = try temp.write(
      "codex/sessions/2026/11/27/rollout-2026-11-27T10-00-00-\(threadID).jsonl",
      rollout.joined(separator: "\n") + "\n", modified: start.addingTimeInterval(60)
    )
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
    return AgentHome(temp: temp, lstart: formatter.string(from: start))
  }

  func claude(runner: any CommandRunner) -> ClaudeCodeEnricher {
    ClaudeCodeEnricher(
      configuration: .init(baseDirectory: claudeDirectory, claudeExecutable: Self.claudeExecutable),
      runner: runner
    )
  }

  func codex() -> CodexEnricher {
    CodexEnricher(configuration: .init(baseDirectory: codexDirectory))
  }

  /// What the enrichers themselves say about the two agents: the oracle for "status via the enrichers".
  func enricherStates() async -> (claude: AgentEnrichment?, codex: AgentEnrichment?) {
    let runner = FakeCommandRunner { request in respondCommon(request) }
    let claude = await claude(runner: runner).enrich(pids: [Self.claudePid])[Self.claudePid]
    let start = ProcessInspector.parseStartTimes("\(Self.codexPid) \(lstart)")[Self.codexPid] ?? Date()
    let process = CodexProcess(pid: Self.codexPid, cwd: Self.codexCwd, startedAt: start)
    let codex = await codex().enrich(processes: [process])[Self.codexPid]
    return (claude, codex)
  }

  /// Answers the commands every terminal adapter shares: `ps -o lstart`, `lsof`, `git` and the fake
  /// `claude agents --json` (which fails, so the state files are used). Nil for anything else.
  func respondCommon(_ request: CommandRequest) -> CommandResult? {
    switch request.executable {
    case "/bin/ps" where request.arguments.first == "-o": .ok("\(Self.codexPid) \(lstart)\n")
    case "/usr/sbin/lsof": .ok(lsofOutput)
    case Self.claudeExecutable: CommandResult(status: 1, stdout: Data())
    case "/usr/bin/git": Self.gitReply(request.arguments)
    default: nil
    }
  }

  var lsofOutput: String {
    [
      "p\(Self.claudePid)", "n\(Self.claudeCwd)",
      "p\(Self.codexPid)", "n\(Self.codexCwd)",
      "p20003", "n\(Self.shellCwd)",
    ].joined(separator: "\n")
  }

  static func gitReply(_ args: [String]) -> CommandResult {
    let cwd = args[1]
    guard args.contains("--show-toplevel") else { return .ok("agent-1\n") }
    guard cwd.hasPrefix("/Users/example/claude-repo") else { return CommandResult(status: 128, stdout: Data()) }
    return .ok("\(cwd)\n/Users/example/claude-repo/.git\n")
  }

  func cleanup() {
    temp.cleanup()
  }
}
