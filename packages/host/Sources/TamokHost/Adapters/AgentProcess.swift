import Foundation
import Synchronization
import TamokProtocol

/// Coding agents Tamok recognises in a process tree.
public enum AgentKind: String, Equatable, Sendable {
  case claude
  case codex
  case opencode
  case gemini
  case pi
  case kimi
}

/// What an agent enricher (Claude Code, Codex) knows about one running agent process.
public struct AgentEnrichment: Equatable, Sendable {
  public var agent: AgentKind
  /// The agent's own session or thread id.
  public var agentSessionID: String?
  /// A shared-daemon launch match can associate inbox status, but cannot select a conversation or authorize input.
  var codexHookThreadID: String?
  /// The foreground TUI listener verified for a shared-daemon thread.
  var codexTUIPort: UInt16?
  public var title: String?
  public var state: SessionState
  public var statusSource: StatusSource
  public var updatedAt: Date?
  public var cwd: String?
  /// Last assistant line, capped at `WireLimits.maxPreviewCharacters`.
  public var preview: String?
  public var transcriptPath: String?
  /// When the agent last did something, from the transcript tail (TailActivity.swift), never its mtime.
  public var lastActivityAt: Date?
  /// The transcript's last tool call or assistant line, the adapter's fallback activity line.
  public var activityLine: String?
  /// Helper agents this agent started (TAM-47); nil when the enricher has none to report.
  public var subagents: [SubagentSummary]?
  public var model: SessionModel?
  /// The turn has ended, but background shells the agent started still run (Claude Code's `shell` status after its
  /// turn-end record). The agent accepts input; `state` is then `.idle`.
  public var backgroundShellsAfterTurn = false

  public init(
    agent: AgentKind,
    agentSessionID: String? = nil,
    title: String? = nil,
    state: SessionState,
    statusSource: StatusSource,
    updatedAt: Date? = nil,
    cwd: String? = nil,
    preview: String? = nil,
    transcriptPath: String? = nil,
    lastActivityAt: Date? = nil,
    activityLine: String? = nil,
    subagents: [SubagentSummary]? = nil,
    model: SessionModel? = nil
  ) {
    self.agent = agent
    self.agentSessionID = agentSessionID
    self.title = title
    self.state = state
    self.statusSource = statusSource
    self.updatedAt = updatedAt
    self.cwd = cwd
    self.preview = preview
    self.transcriptPath = transcriptPath
    self.lastActivityAt = lastActivityAt
    self.activityLine = activityLine
    self.subagents = subagents
    self.model = model
  }
}

/// The result of walking a terminal session's process tree.
public struct AgentProcessMatch: Equatable, Sendable {
  /// Innermost shell (or the root when the session runs no shell); its cwd is the session's cwd.
  public var shellPid: Int32
  /// First non-shell process under the shell layers (the foreground job), if any.
  public var foregroundPid: Int32?
  public var agent: AgentKind?
  /// Extended coding-agent ID from `AgentCatalog` when `agent` is nil (e.g. `aider`, `goose`, `droid`).
  public var catalogAgent: String?

  public init(shellPid: Int32, foregroundPid: Int32?, agent: AgentKind?, catalogAgent: String? = nil) {
    self.shellPid = shellPid
    self.foregroundPid = foregroundPid
    self.agent = agent
    self.catalogAgent = catalogAgent
  }

  /// The agent's pid when the foreground process is a recognised agent.
  public var agentPid: Int32? {
    agent == nil ? nil : foregroundPid
  }

  /// Wire agent identifier when any catalog coding agent (rich or extended) is running.
  public var resolvedAgentName: String? {
    agent?.rawValue ?? catalogAgent
  }
}

/// Finds the agent in a zmx/tmux-style tree: session → (`login` →) shell → agent. Ported from the
/// supa-attach prototype, with a preference for an agent child when the shell has several children.
public enum AgentProcessFinder {
  /// A version-named Claude binary ("2.1.30"). Compiled once; this runs for every scanned process.
  private static let versionName = Mutex(/\d+\.\d+\.\d+/)

  static let shells: Set<String> = [
    "login", "zsh", "-zsh", "bash", "-bash", "sh", "-sh", "fish", "-fish", "nu", "-nu", "dash", "-dash",
  ]

  /// Basename of the executable (first argv token, handling macOS `.app` bundle paths that contain spaces).
  public static func executable(of command: String) -> String {
    let first = command.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
    if let bundled = bundledExecutable(of: command, firstToken: first) {
      return bundled
    }
    return (first as NSString).lastPathComponent
  }

  /// Extracts the executable basename from a macOS `.app` path that may contain spaces (for example
  /// `/Users/.../Tamok Workspace.app/Contents/Helpers/TamokHost.app/Contents/MacOS/tamok-keeper --flag`).
  private static func bundledExecutable(of command: String, firstToken: String) -> String? {
    guard command.hasPrefix("/"),
          !firstToken.contains("/bin/"), !firstToken.contains("/sbin/") else { return nil }
    for marker in [".app/Contents/MacOS/", ".app/Contents/Resources/"] {
      guard let range = command.range(of: marker) else { continue }
      let prefix = command[..<range.lowerBound]
      guard !prefix.contains(" /"), !prefix.contains(" -"), !prefix.contains("\t"),
            !prefix.contains("\n") else { continue }
      let after = command[range.upperBound...]
      let token = after.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
      let name = (token as NSString).lastPathComponent
      if !name.isEmpty, name != "/", name != "." {
        return name
      }
    }
    return nil
  }

  /// Recognises claude (native binary, version-named binary or npm `node …/claude`), codex, opencode and
  /// interactive Antigravity (`agy`), Pi and Kimi Code.
  public static func agent(of command: String) -> AgentKind? {
    let exe = executable(of: command)
    switch exe {
    case "claude": return .claude
    case "codex": return .codex
    case "opencode": return .opencode
    case "agy": return GeminiParsers.isInteractive(command) ? .gemini : nil
    case "pi": return PiParsers.isInteractive(command) ? .pi : nil
    case _ where KimiParsers.isTitle(exe): return KimiParsers.isInteractive(command) ? .kimi : nil
    default: break
    }
    if versionName.withLock({ exe.wholeMatch(of: $0) != nil }) {
      return .claude
    }
    if exe == "node" || exe == "bun" {
      return scriptAgent(in: command)
    }
    return nil
  }

  private static func scriptAgent(in command: String) -> AgentKind? {
    let tokens = command.split(separator: " ", maxSplits: 2)
    guard tokens.count > 1 else { return nil }
    let script = String(tokens[1])
    let name = (script as NSString).lastPathComponent
    if name == "claude" || script.contains("@anthropic-ai/claude-code") {
      return .claude
    }
    if name == "codex" || script.contains("@openai/codex") {
      return .codex
    }
    if name == "opencode" {
      return .opencode
    }
    if PiParsers.isScriptPath(script) {
      return PiParsers.isInteractive(command) ? .pi : nil
    }
    return KimiParsers.isInteractive(command) ? .kimi : nil
  }

  public static func find(root: Int32, in table: ProcessTable) -> AgentProcessMatch {
    find(root: root, in: table, foreground: CodexTerminalProcess.isForeground)
  }

  static func find(
    root: Int32, in table: ProcessTable, foreground: (Int32, Int32) -> Bool?,
    kimiTerminal: (Int32) -> Bool? = KimiTerminal.isInteractive
  ) -> AgentProcessMatch {
    var shell = root
    var current: Int32? = root
    var depth = 0
    while let pid = current, let entry = table.entries[pid], shells.contains(executable(of: entry.command)), depth < 8 {
      shell = pid
      current = job(under: pid, children: table.children(of: pid), foreground: foreground)
      depth += 1
    }
    guard let foreground = current, let entry = table.entries[foreground] else {
      return AgentProcessMatch(shellPid: shell, foregroundPid: nil, agent: nil)
    }
    var rich = agent(of: entry.command)
    if rich == .kimi, kimiTerminal(foreground) == false {
      rich = nil
    }
    let extended = rich == nil ? AgentCatalog.matchExtended(command: entry.command)?.id : nil
    return AgentProcessMatch(shellPid: shell, foregroundPid: foreground, agent: rich, catalogAgent: extended)
  }

  private static func job(
    under shell: Int32, children: [ProcessTable.Entry], foreground: (Int32, Int32) -> Bool?
  ) -> Int32? {
    var candidates = children
    if children.contains(where: {
      let kind = agent(of: $0.command)
      return kind == .codex || kind == .gemini || kind == .kimi
    }) {
      let jobs = children.map { (child: $0, active: foreground($0.pid, shell)) }
      if jobs.contains(where: { $0.active != nil }) {
        candidates = jobs.filter { $0.active == true }.map(\.child)
      }
      if candidates.count(where: { agent(of: $0.command) != nil }) > 1 {
        return nil
      }
    }
    return (
      candidates.first { agent(of: $0.command) != nil }
        ?? candidates.first { AgentCatalog.matchExtended(command: $0.command) != nil }
        ?? candidates.first
    )?.pid
  }
}

/// Batched process facts that `ps` alone does not give: cwd (`lsof`) and start time (`ps -o lstart`).
public struct ProcessInspector: Sendable {
  let runner: any CommandRunner

  public init(runner: any CommandRunner) {
    self.runner = runner
  }

  public func snapshot() async -> ProcessTable {
    let result = try? await runner.run(CommandRequest("/bin/ps", ["-axo", "pid=,ppid=,command="]))
    let isComplete = result?.status == 0 && result?.truncated == false
    if !isComplete {
      DiscoveryCoverage.incomplete()
    }
    return ProcessTable(psOutput: result?.stdoutString ?? "", isComplete: isComplete)
  }

  /// cwd per pid from one `lsof -a -d cwd -p a,b,c -Fpn` call. Missing pids are simply absent.
  public func cwds(of pids: [Int32]) async -> [Int32: String] {
    await cwdsWithStatus(of: pids).values
  }

  func cwdsWithStatus(of pids: [Int32]) async -> (values: [Int32: String], isComplete: Bool) {
    guard !pids.isEmpty else { return ([:], true) }
    let list = pids.map(String.init).joined(separator: ",")
    let request = CommandRequest("/usr/sbin/lsof", ["-a", "-d", "cwd", "-p", list, "-Fpn"], maxOutputBytes: 1024 * 1024)
    guard let result = try? await runner.run(request), !result.truncated else {
      DiscoveryCoverage.incomplete()
      return ([:], false)
    }
    let isComplete = result.status == 0
    if !isComplete {
      DiscoveryCoverage.incomplete()
    }
    return (Self.parseLsof(result.stdoutString), isComplete)
  }

  static func parseLsof(_ output: String) -> [Int32: String] {
    var cwds: [Int32: String] = [:]
    var current: Int32?
    for line in output.split(separator: "\n") {
      if line.hasPrefix("p") {
        current = Int32(line.dropFirst())
      } else if line.hasPrefix("n"), let pid = current, cwds[pid] == nil {
        cwds[pid] = decodeLsofName(String(line.dropFirst()))
      }
    }
    return cwds
  }

  /// lsof prints bytes outside printable ASCII as `\xNN` and a backslash as `\\` (so "Søknad" arrives as
  /// "S\xc3\xb8knad"). Turn those back into bytes and decode UTF-8; anything malformed stays as written.
  static func decodeLsofName(_ name: String) -> String {
    guard name.contains("\\") else { return name }
    let input = Array(name.utf8)
    var bytes: [UInt8] = []
    bytes.reserveCapacity(input.count)
    var index = 0
    func hex(_ byte: UInt8) -> UInt8? {
      switch byte {
      case UInt8(ascii: "0") ... UInt8(ascii: "9"): byte - UInt8(ascii: "0")
      case UInt8(ascii: "a") ... UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
      case UInt8(ascii: "A") ... UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 10
      default: nil
      }
    }
    while index < input.count {
      let byte = input[index]
      if byte == UInt8(ascii: "\\"), index + 1 < input.count {
        let next = input[index + 1]
        if next == UInt8(ascii: "\\") {
          bytes.append(next)
          index += 2
          continue
        }
        if next == UInt8(ascii: "x"), index + 3 < input.count,
           let high = hex(input[index + 2]), let low = hex(input[index + 3])
        {
          bytes.append(high << 4 | low)
          index += 4
          continue
        }
      }
      bytes.append(byte)
      index += 1
    }
    return String(validating: bytes, as: UTF8.self) ?? name
  }

  /// Start time per pid from one `ps -o pid=,lstart= -p a,b,c` call (C locale).
  public func startTimes(of pids: [Int32]) async -> [Int32: Date] {
    await startTimesWithStatus(of: pids).values
  }

  func startTimesWithStatus(of pids: [Int32]) async -> (values: [Int32: Date], isComplete: Bool) {
    guard !pids.isEmpty else { return ([:], true) }
    let list = pids.map(String.init).joined(separator: ",")
    let request = CommandRequest("/bin/ps", ["-o", "pid=,lstart=", "-p", list], environment: ["LC_ALL": "C"])
    guard let result = try? await runner.run(request), !result.truncated else {
      DiscoveryCoverage.incomplete()
      return ([:], false)
    }
    let isComplete = result.status == 0
    if !isComplete {
      DiscoveryCoverage.incomplete()
    }
    return (Self.parseStartTimes(result.stdoutString), isComplete)
  }

  static func parseStartTimes(_ output: String, timeZone: TimeZone = .current) -> [Int32: Date] {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = timeZone
    formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
    var result: [Int32: Date] = [:]
    for line in output.split(separator: "\n") {
      let parts = line.split(separator: " ", omittingEmptySubsequences: true)
      guard parts.count >= 6, let pid = Int32(parts[0]) else { continue }
      if let date = formatter.date(from: parts[1 ... 5].joined(separator: " ")) {
        result[pid] = date
      }
    }
    return result
  }
}

/// A `changes()` stream that yields only when `signal()` is called. Sources without push signals
/// keep one so the registry can still be nudged (for example by a hook event).
final class ChangeSignal: Sendable {
  private let continuations = Mutex<[AsyncStream<Void>.Continuation]>([])

  func stream() -> AsyncStream<Void> {
    let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    continuations.withLock { $0.append(continuation) }
    return stream
  }

  func signal() {
    for continuation in continuations.withLock({ $0 }) {
      continuation.yield()
    }
  }
}
