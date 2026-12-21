import Foundation
import TamokProtocol

/// One source of sessions (zmx, herdr, tmux, Rex, Claude Code, Codex, ...).
/// Every source is an adapter behind this interface (docs/CLAUDE.md, non-negotiable 1).
///
/// Rules for implementations:
/// - Reading is free; the write methods run only because a paired client tapped something.
/// - Everything read from sessions is untrusted: cap sizes (`WireLimits`), never execute or follow it,
///   never log contents.
/// - Throw `SourceError.notSupported` for capabilities the source lacks; the session's
///   `capabilities` must match what the methods actually do.
public protocol SessionSource: Sendable {
  /// Stable id, used as the prefix of session ids ("zmx", "herdr", "fixture").
  var id: String { get }

  /// Read-only choices for starting in a catalog folder. Only explicit starts may create anything.
  func startTargets(path: String) async throws -> [StartTarget]
  /// Starts a new terminal, returning its raw session id. Never types into an existing agent.
  func start(_ launch: AgentLaunch, targetId: String) async throws -> String
  func createStartWorktree(repo: RepoEntry, branch: String) async throws -> String

  /// Current sessions from this source. Called on start, on `changes()` ticks, and on a timer.
  func discover() async throws -> [SessionSummary]

  /// Ticks whenever this source knows something changed (file watcher, socket event, hook).
  /// Sources without push signals return a stream that never yields; the registry polls them.
  func changes() -> AsyncStream<Void>

  func transcript(sessionID: String, limit: Int) async throws -> [TranscriptEntry]
  func terminalHistory(sessionID: String) async throws -> TerminalHistory?
  func terminalHistory(sessionID: String, before: TerminalHistoryCursor?) async throws -> TerminalHistory?
  func screen(sessionID: String) async throws -> ScreenSnapshot?
  /// A screen captured after this call started, for sources whose `screen` can join a read already in flight.
  func freshScreen(sessionID: String) async throws -> ScreenSnapshot?
  /// A fresh, bounded screen for the last check before terminal input. Nil means the check failed.
  func inputScreen(sessionID: String) async throws -> String?
  /// Pastes `text` (bracketed paste where the terminal supports it) and then presses Enter.
  func send(text: String, sessionID: String) async throws
  func send(key: TerminalKey, sessionID: String) async throws
  /// Pastes `text` without pressing Enter (keys sheet → Paste). Defaults to `SourceError.notSupported`.
  func paste(text: String, sessionID: String) async throws
  /// Closes a managed terminal session on explicit client confirmation. Defaults to `SourceError.notSupported`.
  func closeSession(sessionID: String, force: Bool) async throws
  func approvalEvidence(permissionID: String, sessionID: String) async throws -> Data
  func answer(permissionID: String, decision: PermissionDecision, sessionID: String) async throws
  func answer(
    permissionID: String,
    decision: PermissionDecision,
    sessionID: String,
    reviewedLiveTerminal: Bool
  ) async throws
  /// Why this source can never type into its sessions, in words for the user; nil when it can. The registry
  /// answers writes to such sessions with `SourceError.readOnly(writeRefusal)`.
  var writeRefusal: String? { get }
  /// One of the session's subagents' transcript, read-only (TAM-47). Throws `unknownSession` for an id the
  /// session does not have. Defaults to `SourceError.notSupported`.
  func subagentTranscript(sessionID: String, subagentID: String, limit: Int) async throws -> [TranscriptEntry]
  /// Per session id from the last `discover()`, the processes whose whole subtrees make up the session: the
  /// backend's own process where it has one per session (a zmx daemon, a keeper), else the shell or agent. Read by
  /// `SessionResourceSource` (TAM-137) without starting a process. Defaults to none.
  func processRoots() async -> [String: [Int32]]
}

public extension SessionSource {
  func freshScreen(sessionID: String) async throws -> ScreenSnapshot? {
    try await screen(sessionID: sessionID)
  }

  func inputScreen(sessionID: String) async throws -> String? {
    try await screen(sessionID: sessionID)?.vt
  }

  func startTargets(path _: String) async throws -> [StartTarget] {
    []
  }

  func start(_: AgentLaunch, targetId _: String) async throws -> String {
    throw WireError(code: .notSupported, message: "This terminal cannot start agents. Start one on the host instead.")
  }

  func createStartWorktree(repo: RepoEntry, branch: String) async throws -> String {
    try await StartWorktrees(runner: ProcessCommandRunner()).create(repo: repo, branch: branch)
  }

  var writeRefusal: String? {
    nil
  }

  func terminalHistory(sessionID: String, before: TerminalHistoryCursor?) async throws -> TerminalHistory? {
    guard before == nil else { throw SourceError.notSupported }
    return try await terminalHistory(sessionID: sessionID)
  }

  func approvalEvidence(
    permissionID _: String,
    sessionID _: String
  ) async throws -> Data {
    throw SourceError.notSupported
  }

  func answer(
    permissionID: String,
    decision: PermissionDecision,
    sessionID: String,
    reviewedLiveTerminal _: Bool
  ) async throws {
    try await answer(permissionID: permissionID, decision: decision, sessionID: sessionID)
  }

  func terminalHistory(sessionID _: String) async throws -> TerminalHistory? {
    throw SourceError.notSupported
  }

  func paste(text _: String, sessionID _: String) async throws {
    throw SourceError.notSupported
  }

  func closeSession(sessionID _: String, force _: Bool) async throws {
    throw SourceError.notSupported
  }

  /// Declare an implementation `async` too: a direct `await source.processRoots()` prefers this async default over
  /// a synchronous method.
  func processRoots() async -> [String: [Int32]] {
    [:]
  }

  func subagentTranscript(sessionID _: String, subagentID _: String, limit _: Int) async throws -> [TranscriptEntry] {
    throw SourceError.notSupported
  }
}

public enum SourceError: Error, Equatable, Sendable {
  case notSupported
  case unknownSession(String)
  case stalePrompt
  case commandFailed(String)
  /// The source reads and approves only; the text says why (shown on the phone).
  case readOnly(String)
}

/// Build metadata printed by `tamok-host --version`.
public enum HostInfo {
  public static let version = "0.0.1"
  public static let protocolVersion = ProtocolVersion.current
}
