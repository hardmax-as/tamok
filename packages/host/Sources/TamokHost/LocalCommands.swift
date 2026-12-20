import Foundation
import TamokProtocol

/// What the `tamok` command sends to the running host over its local socket (`HostServer+LocalCommands.swift`).
/// Only the host's own signed executable may connect there, so these never leave the Mac.
enum LocalCommand {
  /// The audit's device id for writes that came from the `tamok` command on this Mac.
  static let deviceId = "local-cli"

  /// One session as `tamok ls` prints it.
  struct Row: Codable, Equatable, Sendable {
    var id: String
    var title: String
    var agent: String
    var state: String
    var source: String
    var cwd: String?
    var branch: String?
    /// The program and arguments that attach a terminal to this session on this Mac, when its source has one.
    var attach: [String]?
  }

  struct TargetsRequest: Codable, Equatable, Sendable {
    var path: String
  }

  struct Targets: Codable, Equatable, Sendable {
    var repoId: String
    var targets: [StartTarget]
  }

  /// `tamok start`: one explicit start, audited like a start from the phone.
  struct StartRequest: Codable, Equatable, Sendable {
    var requestId: String
    var path: String
    var newBranch: String?
    var agent: StartAgent
    var brief: String
    /// A start target id from `tamok targets`; nil takes the first one the host offers for the folder.
    var target: String?
  }

  struct Failure: Codable, Equatable, Sendable, Error {
    var message: String
  }

  /// Untrusted terminal text made safe to print in a terminal: CSI and OSC sequences go, then every other control
  /// character, so a title can never move the cursor, set the window title or change colours.
  static func plain(_ text: String) -> String {
    let withoutSequences = text
      .replacing(/\x{1B}\[[0-?]*[ -\/]*[@-~]/, with: "")
      .replacing(/\x{1B}\][^\x{07}\x{1B}]*(\x{07}|\x{1B}\\)?/, with: "")
    return String(String.UnicodeScalarView(withoutSequences.unicodeScalars.filter { scalar in
      scalar == "\n" || !(scalar.value < 0x20 || (0x7F ... 0x9F).contains(scalar.value))
    }))
  }

  static func state(_ state: SessionState) -> String {
    switch state {
    case .working: "working"
    case let .needsYou(reason): "needs-you:\(reason.rawValue)"
    case .idle: "idle"
    case .done: "done"
    case .failed: "failed"
    case .unknown: "unknown"
    }
  }
}

extension HostServer {
  /// The sessions every paired phone sees, as rows; parked ones included.
  func localSessions() async -> [LocalCommand.Row] {
    var rows: [LocalCommand.Row] = []
    for session in await registry.sessions {
      await rows.append(LocalCommand.Row(
        id: session.id,
        title: LocalCommand.plain(session.title),
        agent: session.agent,
        state: LocalCommand.state(session.state),
        source: session.source,
        cwd: session.cwd,
        branch: session.branch,
        attach: registry.attachCommand(sessionID: session.id)
      ))
    }
    return rows.sorted { $0.id < $1.id }
  }

  /// The catalog repository that owns `path` (its root or one of its worktrees) and the start targets for it.
  func localTargets(path: String) async throws -> LocalCommand.Targets {
    guard let repo = await repos?.latest?.catalog.repos.first(where: { repo in
      repo.id == path || repo.worktrees?.contains { $0.path == path } == true
    }) else {
      throw LocalCommand.Failure(message: "\(path) is not a folder or worktree in this host's catalog.")
    }
    let options = try await starts.options(requestId: "local-cli-targets", repoId: repo.id, path: path)
    return LocalCommand.Targets(repoId: repo.id, targets: options.targets)
  }

  /// One start from `tamok start`: through the start service's gate, idempotency and audit, as the local device.
  func localStart(_ request: LocalCommand.StartRequest) async throws -> StartSessionResult {
    let found = try await localTargets(path: request.path)
    let target: StartTarget? = if let id = request.target {
      found.targets.first { $0.id == id }
    } else {
      found.targets.first
    }
    guard let target else {
      let message = request.target == nil
        ? "No terminal can start a session in \(request.path). Start zmx, tmux or another terminal first."
        : "No start target \(request.target ?? "") for \(request.path). Run tamok targets to see them."
      throw LocalCommand.Failure(message: message)
    }
    let start = StartSessionRequest(
      sourceId: target.sourceId, targetId: target.id,
      place: StartPlace(repoId: found.repoId, path: request.path, newBranch: request.newBranch),
      agent: request.agent, brief: request.brief
    )
    return await starts.startLocally(start, requestId: request.requestId)
  }
}
