import Foundation
import TamokProtocol

/// Live Pi process metadata gathered by `TerminalAgentScan`.
struct PiProcess: Equatable, Sendable {
  var pid: Int32
  var cwd: String?
  var command: String
}

/// Parses Pi CLI command lines without executing anything.
enum PiParsers {
  struct CommandFlags: Equatable, Sendable {
    var sessionID: String?
    var model: String?
    var thinking: String?
  }

  private static let nonInteractiveSubcommands: Set<String> = [
    "install", "remove", "uninstall", "update", "list", "config", "auth", "mcp",
  ]

  private static let nonInteractiveFlags: Set<String> = [
    "-h", "--help", "-v", "--version", "-p", "--print", "--export", "--list-models",
  ]

  private static let valueFlags: Set<String> = [
    "--provider", "--model", "--api-key", "--system-prompt", "--append-system-prompt",
    "--mode", "--name", "-n", "--session", "--session-id", "--fork", "--session-dir",
    "--agent-dir", "--models", "--tools", "-t", "--exclude-tools", "-xt", "--thinking",
    "--extension", "-e", "--skill", "--prompt-template", "--theme", "--use-theme",
    "--export", "--tui-mode",
  ]

  static func isScriptPath(_ script: String) -> Bool {
    let name = (script as NSString).lastPathComponent
    return name == "pi"
      || script.contains("@earendil-works/pi-coding-agent")
      || script.contains("@mariozechner/pi-coding-agent")
      || script.contains("/pi-coding-agent/")
  }

  /// True for an interactive `pi` coding-agent process; false for subcommands, print/RPC/JSON modes, and help/version.
  static func isInteractive(_ command: String) -> Bool {
    let args = piArguments(from: command)
    guard !args.isEmpty else { return false }
    var index = 1
    var sawFirstPositional = false
    while index < args.count {
      let token = args[index]
      if token == "--" {
        return true
      }
      if isNonInteractiveFlag(token, next: index + 1 < args.count ? args[index + 1] : nil) {
        return false
      }
      if valueFlags.contains(token) {
        index += 2
        continue
      }
      if !token.hasPrefix("-") {
        if !sawFirstPositional, nonInteractiveSubcommands.contains(token) {
          return false
        }
        sawFirstPositional = true
      }
      index += 1
    }
    return true
  }

  private static func isNonInteractiveFlag(_ token: String, next: String?) -> Bool {
    if nonInteractiveFlags.contains(token)
      || token.hasPrefix("--export=")
      || token.hasPrefix("--list-models=")
    {
      return true
    }
    if token == "--mode", let next {
      return next == "json" || next == "rpc"
    }
    if token.hasPrefix("--mode=") {
      let mode = String(token.dropFirst("--mode=".count))
      return mode == "json" || mode == "rpc"
    }
    return false
  }

  /// Extracts explicit `--session` / `--session-id`, `--model`, and `--thinking` flags from an interactive command
  /// line.
  static func commandFlags(_ command: String) -> CommandFlags {
    let args = piArguments(from: command)
    guard !args.isEmpty else { return CommandFlags() }
    var flags = CommandFlags()
    var index = 1
    while index < args.count {
      let token = args[index]
      if token == "--" {
        break
      }
      if token == "--session" || token == "--session-id", index + 1 < args.count {
        flags.sessionID = validatedSessionID(args[index + 1])
        index += 2
        continue
      }
      if token.hasPrefix("--session=") {
        flags.sessionID = validatedSessionID(String(token.dropFirst("--session=".count)))
        index += 1
        continue
      }
      if token.hasPrefix("--session-id=") {
        flags.sessionID = validatedSessionID(String(token.dropFirst("--session-id=".count)))
        index += 1
        continue
      }
      if token == "--model", index + 1 < args.count {
        flags.model = cleanedFlag(args[index + 1])
        index += 2
        continue
      }
      if token.hasPrefix("--model=") {
        flags.model = cleanedFlag(String(token.dropFirst("--model=".count)))
        index += 1
        continue
      }
      if token == "--thinking", index + 1 < args.count {
        flags.thinking = cleanedFlag(args[index + 1])
        index += 2
        continue
      }
      if token.hasPrefix("--thinking=") {
        flags.thinking = cleanedFlag(String(token.dropFirst("--thinking=".count)))
        index += 1
        continue
      }
      index += 1
    }
    return flags
  }

  private static func piArguments(from command: String) -> [String] {
    let tokens = command.split(whereSeparator: \.isWhitespace).map(String.init)
    guard let first = tokens.first else { return [] }
    let exe = (first as NSString).lastPathComponent
    if exe == "pi" {
      return tokens
    }
    if exe == "node" || exe == "bun" {
      for index in 1 ..< tokens.count {
        let token = tokens[index]
        if token == "--" {
          let next = index + 1
          return next < tokens.count && isScriptPath(tokens[next]) ? Array(tokens[next...]) : []
        }
        if !token.hasPrefix("-") {
          return isScriptPath(token) ? Array(tokens[index...]) : []
        }
      }
    }
    return []
  }

  private static func validatedSessionID(_ raw: String) -> String? {
    let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleaned.isEmpty, !cleaned.contains("/"), !cleaned.hasPrefix("-"), PiHistory.validID(cleaned) else {
      return nil
    }
    return cleaned
  }

  private static func cleanedFlag(_ raw: String) -> String? {
    let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).oneLine(limit: 120)
    return cleaned.isEmpty ? nil : cleaned
  }
}

/// Enriches live Pi processes running inside any terminal adapter by joining kernel-verified `PiStatusDirectory`
/// reports (matched on exact PID) and unique stored session transcripts (matched on exact native session ID).
public actor PiEnricher {
  private let statusDirectory: @Sendable () -> PiStatusDirectory?
  private let sessionDirectory: @Sendable () -> PiSessionDirectory?

  init(
    statusDirectory: @escaping @Sendable () -> PiStatusDirectory? = { PiStatusDirectory.configured() },
    sessionDirectory: @escaping @Sendable () -> PiSessionDirectory? = { PiSessionDirectory.configured() }
  ) {
    self.statusDirectory = statusDirectory
    self.sessionDirectory = sessionDirectory
  }

  func enrich(processes: [PiProcess]) async -> [Int32: AgentEnrichment] {
    guard !processes.isEmpty else { return [:] }
    let reports = statusDirectory()?.reports() ?? [:]
    let reportsByPID = Dictionary(grouping: reports.values, by: \.pid)
      .compactMapValues { $0.count == 1 ? $0.first : nil }
    let wantedIDs: Set<String> = Set(processes.compactMap { process in
      reportsByPID[process.pid]?.session ?? PiParsers.commandFlags(process.command).sessionID
    })
    let archives = wantedIDs.isEmpty ? [:] : uniqueTranscriptPaths(for: wantedIDs)

    var result: [Int32: AgentEnrichment] = [:]
    for process in processes {
      let report = reportsByPID[process.pid]
      let flags = PiParsers.commandFlags(process.command)
      let sessionID = report?.session ?? flags.sessionID
      let archive = sessionID.flatMap { archives[$0] }
      let tail = archive.flatMap { Self.tailSummary(path: $0.path, header: $0.header) }
      let model = flags.model.map { SessionModel(name: $0, effort: flags.thinking) }
      let folder = (process.cwd ?? archive?.header.cwd).map { ($0 as NSString).lastPathComponent.oneLine(limit: 140) }
      let title = sessionID.map { id in
        folder.map { "Pi · \($0) · \(id.prefix(16))" } ?? "Pi · \(id.prefix(16))"
      }
      result[process.pid] = AgentEnrichment(
        agent: .pi,
        agentSessionID: sessionID,
        title: title,
        state: report?.state ?? .unknown,
        statusSource: report != nil ? .hook : .heuristic,
        updatedAt: report?.date ?? tail?.lastActivityAt,
        cwd: process.cwd ?? archive?.header.cwd,
        preview: tail?.preview,
        transcriptPath: archive?.path,
        lastActivityAt: tail?.lastActivityAt,
        activityLine: tail?.activityLine,
        model: model
      )
    }
    return result
  }

  public func transcript(path: String, limit: Int) async -> [TranscriptEntry] {
    let deadline = ContinuousClock.now + .seconds(2)
    guard let file = PiSessionFile(path),
          let data = file.read(until: deadline),
          let header = PiHistory.Header.read(data),
          let entries = try? PiHistory.transcript(data, header: header, limit: limit, until: deadline)
    else { return [] }
    return entries
  }

  private func uniqueTranscriptPaths(for wantedIDs: Set<String>) -> [String: (path: String, header: PiHistory.Header)] {
    guard let directory = sessionDirectory(), directory.exists else { return [:] }
    let deadline = ContinuousClock.now + .milliseconds(400)
    var matches: [String: [(path: String, header: PiHistory.Header)]] = [:]
    for file in directory.files(until: deadline) {
      guard ContinuousClock.now < deadline else { break }
      guard let head = PiSessionFile(file)?.read(headerOnly: true, until: deadline),
            let header = PiHistory.Header.read(head),
            wantedIDs.contains(header.id)
      else { continue }
      matches[header.id, default: []].append((file, header))
    }
    return matches.compactMapValues { $0.count == 1 ? $0.first : nil }
  }

  private struct TailSummary {
    let preview: String?
    let lastActivityAt: Date?
    let activityLine: String?
  }

  private static func tailSummary(path: String, header: PiHistory.Header) -> TailSummary? {
    let deadline = ContinuousClock.now + .milliseconds(250)
    guard let file = PiSessionFile(path),
          let data = file.read(until: deadline),
          let entries = try? PiHistory.transcript(data, header: header, limit: 20, until: deadline)
    else { return nil }
    let lastAssistant = entries.last { $0.role == .assistant }
    let lastVisible = entries.last
    let preview = lastAssistant?.text.oneLine(limit: WireLimits.maxPreviewCharacters)
    let activityLine = lastVisible?.text.oneLine(limit: WireLimits.maxPreviewCharacters)
    let lastActivityAt = entries.compactMap(\.timestamp).last
    return TailSummary(preview: preview, lastActivityAt: lastActivityAt, activityLine: activityLine)
  }
}
