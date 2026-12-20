import Foundation
import Synchronization
import TamokProtocol

/// One line of `zmx ls` (zmx 0.8.1 and 1.0.x: tab-separated `key=value` fields, labels appended as
/// extra fields, `→ ` prefix on the caller's own session; docs/versions/2026-11-27-zmx-ls.md).
public struct ZmxSessionEntry: Equatable, Sendable {
  public var name: String
  /// The process zmx started in the session: usually `login` in front of the user's shell.
  public var pid: Int32
  public var clients: Int
  public var created: Date?
  /// The directory zmx started the session in (the agent's live cwd comes from `lsof`).
  public var cwd: String?
  public var command: String?
  public var labels: [String: String]
  public var isCurrent: Bool
  var installation: ZmxInstallation?

  var socketKey: String {
    installation?.directory.appending(component: name).path ?? name
  }
}

public enum ZmxParsers {
  static let knownKeys: Set<String> = ["name", "pid", "clients", "created", "cwd", "cmd", "ended", "exit_code"]

  /// Parses `zmx ls`. Error lines (`name=…\terr=…\tstatus=…`) and lines without a pid are skipped.
  public static func list(_ output: String) -> [ZmxSessionEntry] {
    listWithErrors(output).entries
  }

  /// `zmx get <name>`: space-separated `k=v` (keys and values are `[A-Za-z0-9._-]`).
  public static func labels(_ output: String) -> [String: String] {
    var labels: [String: String] = [:]
    for pair in output.split(whereSeparator: \.isWhitespace) {
      guard let equals = pair.firstIndex(of: "=") else { continue }
      labels[String(pair[..<equals])] = String(pair[pair.index(after: equals)...])
    }
    return labels
  }

  public static func bytes(for key: TerminalKey) -> String {
    TerminalText.bytes(for: key)
  }

  /// What a terminal session receives for one composer message: the text as one bracketed paste (so
  /// multi-line text arrives as one message), then Enter as a separate write. Empty when nothing is left
  /// after sanitising. Shared by `ZmxSource` and the fixture agent, so the E2E checks the real bytes.
  public static func textChunks(_ text: String) -> [String] {
    let clean = TerminalText.pasteable(text)
    guard !clean.isEmpty, let paste = TerminalText.bracketed(clean) else { return [] }
    return [paste, "\r"]
  }

  /// Compiled once; every discovery pass checks every listed session.
  private static let addressableName = Mutex(/[A-Za-z0-9_.][A-Za-z0-9_.:@+-]{0,127}/)

  /// Require a named socket. Dot path components and leading flags cannot identify a session.
  public static func isAddressable(_ name: String) -> Bool {
    name != "." && name != ".." && addressableName.withLock { name.wholeMatch(of: $0) != nil }
  }
}

/// Discovers zmx sessions and their agents through the CLI. Writes use instance-bound zmx IPC.
public actor ZmxSource: SessionSource {
  typealias OpenTerminal = @Sendable (String, Int32, UInt64, Int32, ZmxInstallation.ABI) async throws
    -> any ZmxInputPeer

  public struct Configuration: Sendable {
    public var supacodePath: String?
    var installations: [ZmxInstallation] = []
    public var zmxPath: String
    public var includeShellSessions: Bool
    /// Pause between the bracketed paste and the Enter key, as in the prototype.
    public var enterDelay: Duration
    var broadcastProcess: @Sendable (Int32, Int32) -> BroadcastProcess? = BroadcastProcess.foreground
    var instanceID: @Sendable (ZmxSessionEntry) -> UUID? = ZmxProcessIdentity.instance
    var openTerminal: OpenTerminal = {
      try await ZmxInteractive.open(path: $0, pid: $1, created: $2, shell: $3, abi: $4)
    }

    var controllingTTY: @Sendable (Int32) -> dev_t? = ZmxScreenSizeReader.device(shellPID:)
    var processFacts: @Sendable (Int32) -> KernelProcess.Facts? = KernelProcess.facts
    var graceWindow: TimeInterval = TerminalScanContinuity.defaultGraceWindow
    var now: @Sendable () -> Date = { Date() }

    public init(
      zmxPath: String = ZmxInstallation.bundled,
      supacodePath: String? = RepoCatalogReader.Configuration.findSupacode(),
      includeShellSessions: Bool = true,
      enterDelay: Duration = .zero
    ) {
      self.supacodePath = supacodePath
      self.zmxPath = zmxPath
      self.includeShellSessions = includeShellSessions
      self.enterDelay = enterDelay
    }
  }

  public nonisolated let id = "zmx"
  let configuration: Configuration
  let runner: any CommandRunner
  private let scanner: TerminalAgentScan
  let claude: ClaudeCodeEnricher
  let codex: CodexEnricher
  let gemini: GeminiEnricher
  private let worktrees: WorktreeResolver
  private let changeSignal = ChangeSignal()
  private(set) var records: [String: Record] = [:]
  private var screenSizeReader = ZmxScreenSizeReader()
  /// Screen-only permission evidence, keyed by zmx session name.
  var prompts: [String: ScreenPrompt] = [:]
  /// Spent screen-prompt appearances, so each appearance can be answered at most once.
  var spentPrompts: [UUID] = []
  static let maxSpentPrompts = 64
  /// The plain screens read in the current discovery, so each agent screen is read once per pass.
  private(set) var passScreens: [String: String] = [:]
  /// Dialogs parsed from earlier passes. An unchanged screen is not parsed again.
  private var parsedScreens = ScreenParseCache()
  /// Agent screens read per discovery, at most; a guard against many sessions, not a tuning knob.
  static let maxScreenReads = 32

  public init(
    configuration: Configuration = Configuration(),
    runner: any CommandRunner,
    claude: ClaudeCodeEnricher,
    codex: CodexEnricher,
    gemini: GeminiEnricher = GeminiEnricher(),
    worktrees: WorktreeResolver
  ) {
    self.configuration = configuration
    self.runner = runner
    scanner = TerminalAgentScan(
      inspector: ProcessInspector(runner: runner), claude: claude, codex: codex, gemini: gemini
    )
    self.claude = claude
    self.codex = codex
    self.gemini = gemini
    self.worktrees = worktrees
  }

  public nonisolated func changes() -> AsyncStream<Void> {
    changeSignal.stream()
  }

  /// Lets the host nudge the registry (for example when a hook names a zmx session).
  public nonisolated func signalChange() {
    changeSignal.signal()
  }

  func discoverWithHookThreads() async throws -> (sessions: [SessionSummary], hookThreads: [String: String]) {
    let (listing, scan) = try await scanTerminals()
    let entries = listing.entries
    let instances = entries.map(configuration.instanceID)
    let now = configuration.now()
    await readDialogs(entries, instances: instances, scan: scan)
    var summaries: [SessionSummary] = []
    var fresh: [String: Record] = [:]
    var hookThreads: [String: String] = [:]
    for (index, entry) in entries.enumerated() {
      let hasPrompt = prompts[entry.socketKey] != nil
      guard var record = resolveRecord(
        entry: entry, match: scan.matches[index], scan: scan,
        context: ResolveContext(
          previous: records[entry.socketKey], verified: instances[index], hasPrompt: hasPrompt, now: now
        )
      ) else { continue }
      applyGeminiQueue(
        to: &record, previous: records[entry.socketKey], screen: passScreens[entry.socketKey],
        hasPrompt: hasPrompt, now: now
      )
      fresh[entry.socketKey] = record
      hookThreads[record.sessionID] = record.enrichment?.codexHookThreadID
      await summaries.append(summary(record))
    }
    for record in keptRecords(listing, now: now) {
      fresh[record.entry.socketKey] = record
      hookThreads[record.sessionID] = record.enrichment?.codexHookThreadID
      await summaries.append(summary(record))
    }
    records = fresh
    return (summaries, hookThreads)
  }

  func scanTerminals(mode: CodexDiscoveryMode = .terminal) async throws -> (Listing, TerminalAgentScan.Result) {
    let listing = try await listedEntries()
    return await (listing, scanner.scan(roots: listing.entries.map(\.pid), mode: mode))
  }

  private func summary(_ record: Record) async -> SessionSummary {
    let entry = record.entry
    let enrichment = record.enrichment
    let terminal = TerminalSummary(
      id: record.sessionID, source: id, agent: record.match.agent, detectedAgent: record.match.catalogAgent,
      enrichment: enrichment, cwd: record.cwd,
      paneTitle: entry.labels["title"], placeholder: entry.name, created: entry.created
    )
    let screen = terminal.needsScreen ? passScreens[entry.socketKey] : nil
    var summary = await terminal.make(worktrees: worktrees, screen: screen)
    summary.terminalInstance = record.writable ? record.instance : nil
    summary.capabilities.insert(.readTerminalHistory)
    let prompt = prompts[entry.socketKey].flatMap {
      $0.belongs(to: entry, instance: record.writable ? record.instance : nil) ? $0 : nil
    }
    prompt?.apply(to: &summary)
    if !record.allowsInput {
      summary.codexConversationScope = prompt == nil ? record.conversationScope : nil
      summary.capabilities.subtract([.sendText, .sendKeys, .answerPermission])
      return summary
    }
    summary.capabilities.formUnion(record.takesLiveDraft ? [.liveDraft] : [])
    if !record.writable {
      summary.capabilities.subtract([.sendText, .sendKeys, .answerPermission])
    } else if prompt == nil, let review = record.queueReview {
      summary.state = .working
      summary.queueReview = review
    }
    return summary
  }

  /// A failed or skipped read preserves a known agent wait. A successful read can clear or replace it.
  private func readDialogs(_ entries: [ZmxSessionEntry], instances: [UUID?], scan: TerminalAgentScan.Result) async {
    var next: [String: ScreenPrompt] = [:]
    for index in entries.indices {
      let entry = entries[index]
      if let instance = instances[index], let prompt = prompts[entry.socketKey],
         prompt.belongs(to: entry, instance: instance)
      {
        next[entry.socketKey] = prompt
      }
    }
    passScreens = [:]
    let candidates = entries.indices.filter {
      scan.matches[$0].agent != nil || next[entries[$0].socketKey] != nil
        || (!scan.table.isComplete && records[entries[$0].socketKey]?.match.agent != nil)
    }
    for index in candidates.prefix(Self.maxScreenReads) {
      let entry = entries[index]
      guard let screen = await plainScreen(entry) else { continue }
      passScreens[entry.socketKey] = screen
      guard let dialog = parsedScreens.dialog(for: entry.socketKey, screen: screen) else {
        next[entry.socketKey] = nil
        continue
      }
      let enrichment = scan.enrichment(scan.matches[index])
      if enrichment == nil, let previous = next[entry.socketKey], previous.dialog == dialog {
        continue
      }
      let question = ClaudeTranscriptQuestion.read(enrichment, dialog: dialog)
      next[entry.socketKey] = ScreenPrompt(dialog: dialog, entry: entry, instance: instances[index], question: question)
    }
    parsedScreens.endPass()
    for (name, prompt) in next {
      if let previous = prompts[name], previous.continues(as: prompt) {
        next[name] = previous
      }
    }
    prompts = next
  }

  /// `zmx history <name> --screen` (plain text); nil on any failure. A capture cut at the byte cap is nil too: the
  /// dialog at the bottom of the screen can be in the dropped part, and finding none in the retained part proves
  /// nothing. Live typing and screen-read answers then refuse, as for an unreadable screen.
  func plainScreen(_ entry: ZmxSessionEntry) async -> String? {
    let request = CommandRequest(
      executable(for: entry), ["history", entry.name, "--screen"],
      timeout: .seconds(2),
      maxOutputBytes: WireLimits.maxScreenBytes, environment: entry.installation?.environment ?? [:]
    )
    guard let result = try? await runner.run(request), result.status == 0, !result.truncated else { return nil }
    return String(data: result.stdout, encoding: .utf8)
  }

  public func transcript(sessionID: String, limit: Int) async throws -> [TranscriptEntry] {
    let record = try await record(for: sessionID)
    if record.match.agent == .gemini {
      return try await geminiTranscript(for: record, limit: limit)
    }
    guard let enrichment = record.enrichment else {
      throw SourceError.notSupported
    }
    return try await enrichment.transcript(limit: limit, claude: claude, codex: codex, gemini: gemini)
  }

  public func screen(sessionID: String) async throws -> ScreenSnapshot? {
    let record = try await record(for: sessionID)
    let request = CommandRequest(
      executable(for: record.entry), ["history", record.entry.name, "--vt", "--screen"],
      maxOutputBytes: WireLimits.maxScreenBytes, environment: record.entry.installation?.environment ?? [:]
    )
    let result = try await runner.run(request)
    guard result.status == 0 else { throw SourceError.commandFailed("zmx history exited \(result.status)") }
    let vt = TerminalText.screen(result.stdout)
    let size = screenSizeReader.read(device: configuration.controllingTTY(record.match.shellPid))
    return ScreenSnapshot(sessionId: sessionID, columns: size?.columns, rows: size?.rows, vt: vt, capturedAt: Date())
  }

  public func terminalHistory(sessionID: String) async throws -> TerminalHistory? {
    let record = try await record(for: sessionID)
    let name = record.entry.name
    let size = screenSizeReader.read(device: configuration.controllingTTY(record.match.shellPid))
    let reader = ZmxHistory(
      binary: executable(for: record.entry), runner: runner, environment: record.entry.installation?.environment ?? [:]
    )
    guard let page = try await reader.read(name, size: size) else { return nil }
    try await reader.confirmIdentity(of: record.entry)
    guard records[record.entry.socketKey]?.instance == record.instance else { throw SourceError.stalePrompt }
    return page
  }

  /// Session labels via `zmx get` (labels also arrive with `zmx ls`, which discovery uses).
  public func labels(sessionID: String) async throws -> [String: String] {
    let record = try await record(for: sessionID)
    let result = try await runner.run(CommandRequest(
      executable(for: record.entry), ["get", record.entry.name],
      environment: record.entry.installation?.environment ?? [:]
    ))
    return ZmxParsers.labels(result.stdoutString)
  }
}
