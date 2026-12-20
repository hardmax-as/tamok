import Foundation
import TamokProtocol

extension TmuxSource {
  public func start(_ launch: AgentLaunch, targetId: String) async throws -> String {
    try await TerminalStart.requireTarget(targetId, in: startTargets(path: launch.cwd))
    let format = launch.settings.model == nil ? "#{pane_id}" : "#{pane_id}\t#{pane_pid}"
    let output = try await TerminalStart.run(CommandRequest(
      configuration.tmuxPath,
      ["-S", targetId, "new-window", "-d", "-P", "-F", format, "-c", launch.cwd, "--"] + launch.argv,
      maxOutputBytes: 4096
    ), runner: runner)
    let fields = output.components(separatedBy: "\t")
    guard let pane = fields.first, TmuxParsers.isPaneID(pane) else {
      throw SourceError.commandFailed("tmux returned no pane")
    }
    let id = "tmux:\(TmuxParsers.socketName(targetId)):\(pane)"
    if let name = launch.settings.model, fields.count == 2, let pid = Int32(fields[1]), pid > 0 {
      configuredPanes[id] = ConfiguredPane(
        socket: targetId,
        pid: pid,
        agent: launch.agent.rawValue,
        model: SessionModel(name: name, effort: launch.settings.effort)
      )
    }
    return id
  }

  /// tmux returns the pane PID at creation, before the agent or its conversation appears in discovery.
  struct ConfiguredPane: Equatable {
    let socket: String
    let pid: Int32
    let agent: String
    let model: SessionModel
    var agentPID: Int32?
    var conversation: String?

    /// A partial process tree cannot confirm that the launched agent exited. A fresh launch can also wait for
    /// the agent to appear beneath its original shell. The pane listing still identifies a replaced pane.
    func awaitsIdentification(socket: String, pane: TmuxPane, match: AgentProcessMatch, table: ProcessTable) -> Bool {
      self.socket == socket && pid == pane.pid && (!table.isComplete || (agentPID == nil && match.agent == nil))
    }
  }

  func applyConfiguredModels(
    to sessions: inout [SessionSummary], records: [String: Record], tracking: [String: ConfiguredPane]
  ) {
    for (id, var launch) in tracking where configuredPanes[id] == launch {
      guard let record = records[id], record.socket == launch.socket, record.pane.pid == launch.pid,
            let index = sessions.firstIndex(where: { $0.id == id })
      else {
        configuredPanes[id] = nil
        continue
      }
      let session = sessions[index]
      guard session.agent == launch.agent, session.model == nil, let pid = record.match.agentPid,
            launch.agentPID == nil || launch.agentPID == pid,
            launch.conversation == nil || launch.conversation == session.agentSessionID
      else {
        configuredPanes[id] = nil
        continue
      }
      launch.agentPID = pid
      launch.conversation = session.agentSessionID
      configuredPanes[id] = launch
      sessions[index].model = launch.model
    }
  }

  func resolvedRecord(
    entry: (socket: String, pane: TmuxPane), rawID: String, rawMatch: AgentProcessMatch,
    scan: TerminalAgentScan.Result, now: Date
  ) -> (record: Record, carried: Bool)? {
    let previous = records[rawID]
    let carried = previous?.pane.pid == entry.pane.pid && TerminalScanContinuity.shouldCarry(
      isComplete: scan.table.isComplete, previousHadAgent: previous?.match.agent != nil,
      degradedSince: previous?.degradedSince, now: now, window: configuration.graceWindow
    )
    let match = carried ? previous?.match ?? rawMatch : rawMatch
    guard match.agent != nil || configuration.includeShellSessions else { return nil }
    let record = Record(
      socket: entry.socket, pane: entry.pane, match: match,
      enrichment: carried ? previous?.enrichment : scan.enrichment(match),
      degradedSince: carried ? (previous?.degradedSince ?? now) : nil
    )
    return (record, carried)
  }
}
