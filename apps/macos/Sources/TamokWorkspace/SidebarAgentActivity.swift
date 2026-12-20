import SwiftUI
import TamokClient
import TamokProtocol

/// Shared helper for per-agent live working / needs-you activity across local terminals and loopback host sessions.
extension Workspace {
  /// Distinct agent marks currently in `.working` state inside `path`.
  func workingAgentMarks(in path: String) -> Set<AgentIdentity.Mark> {
    workingAgentMarks(in: [path])
  }

  /// Distinct agent marks currently in `.working` state across `paths`.
  func workingAgentMarks(in paths: [String]) -> Set<AgentIdentity.Mark> {
    agentMarks(in: paths) { $0 == .working }
  }

  /// Distinct agent marks currently in `.needsYou` state inside `path`.
  func needsYouAgentMarks(in path: String) -> Set<AgentIdentity.Mark> {
    needsYouAgentMarks(in: [path])
  }

  /// Distinct agent marks currently in `.needsYou` state across `paths`.
  func needsYouAgentMarks(in paths: [String]) -> Set<AgentIdentity.Mark> {
    agentMarks(in: paths) { state in
      if case .needsYou = state {
        return true
      }
      return false
    }
  }

  /// True when any live agent or terminal in `path` is currently working.
  func checkoutHasWorkingAgent(_ path: String) -> Bool {
    if !workingAgentMarks(in: path).isEmpty {
      return true
    }
    let sessions = localHosts.flatMap { host in
      CheckoutActivity.sessions(host.store.sessions.values, for: path, among: knownCheckouts)
    }
    if sessions.contains(where: { $0.state == .working }) {
      return true
    }
    guard let local else { return false }
    let target = LocalWorkspace.normalizedSidebarPath(path)
    return local.sessions.contains { shell in
      guard !local.hasEnded(shell), !local.agentUnavailable(shell) else { return false }
      let matches = LocalWorkspace.normalizedSidebarPath(shell.folder) == target
        || LocalWorkspace.normalizedSidebarPath(local.workingDirectory(for: shell)) == target
      return matches && resolvedLocalState(for: shell) == .working
    }
  }

  /// A local tab's live state: its own OSC signals first (Claude emits them), else the loopback host's adapter state
  /// for the same Rosta/zmx session (Gemini `agy`, whose host `cwd` may differ from the tab's folder).
  func resolvedLocalState(for shell: LocalShell) -> SessionState? {
    if let signalState = local?.attachment(for: shell.id)?.signals.state, signalState != .unknown {
      return signalState
    }
    return loopbackSessionState(for: shell)
  }

  /// Best-available live state for a tab pane, combining local OSC signals with loopback host state.
  func effectiveSessionState(for pane: WorkspaceLayout.Pane) -> SessionState? {
    guard let key = pane.key else { return nil }
    guard let shell = localShell(key) else {
      return host(key.hostId)?.store.sessions[key.sessionId]?.state
    }
    return resolvedLocalState(for: shell)
  }

  func loopbackSessionState(for shell: LocalShell) -> SessionState? {
    loopbackSession(for: shell)?.state
  }

  /// The loopback host session matching `shell.name` exactly (no folder/agent fallback).
  func exactLoopbackSession(for shell: LocalShell) -> SessionSummary? {
    let targetName = shell.name
    for host in localHosts {
      for session in host.store.sessions.values where
        session.id == targetName || session.id.hasSuffix("_" + targetName)
        || session.id.hasSuffix(":" + targetName)
      {
        return session
      }
    }
    return nil
  }

  /// The loopback host session for a local tab: by exact Rosta/zmx session name, else (for a tab started with an
  /// agent) by working directory and agent mark.
  func loopbackSession(for shell: LocalShell) -> SessionSummary? {
    if let exact = exactLoopbackSession(for: shell) {
      return exact
    }
    let shellMark = shell.mark
    let targetPath = LocalWorkspace.normalizedSidebarPath(local?.workingDirectory(for: shell) ?? shell.folder)
    for host in localHosts {
      for session in host.store.sessions.values {
        guard let shellMark, let cwd = session.cwd,
              LocalWorkspace.normalizedSidebarPath(cwd) == targetPath,
              AgentIdentity(session: session).mark == shellMark
        else { continue }
        return session
      }
    }
    return nil
  }

  private func agentMarks(
    in paths: [String],
    matching predicate: (SessionState) -> Bool
  ) -> Set<AgentIdentity.Mark> {
    let pathSet = Set(paths.map(LocalWorkspace.normalizedSidebarPath))
    var marks: Set<AgentIdentity.Mark> = []
    if let local {
      for shell in local.sessions where !local.hasEnded(shell) && !local.agentUnavailable(shell) {
        let matchesFolder = pathSet.contains(LocalWorkspace.normalizedSidebarPath(shell.folder))
        let matchesWorking = pathSet.contains(LocalWorkspace.normalizedSidebarPath(local.workingDirectory(for: shell)))
        guard matchesFolder || matchesWorking, let state = resolvedLocalState(for: shell), predicate(state)
        else { continue }
        let detected = LocalLiveAgents.shared.mark(for: shell.id)
        let hosted = loopbackSession(for: shell).map { AgentIdentity(session: $0).mark }
        if let mark = detected ?? (local.canStart ? shell.mark : nil) ?? hosted,
           [.claude, .codex, .opencode, .gemini, .pi].contains(mark)
        {
          marks.insert(mark)
        }
      }
    }
    let checkouts = knownCheckouts
    for path in paths {
      for host in localHosts {
        for session in CheckoutActivity.sessions(host.store.sessions.values, for: path, among: checkouts)
          where predicate(session.state)
        {
          let mark = AgentIdentity(session: session).mark
          if [.claude, .codex, .opencode, .gemini, .pi].contains(mark) {
            marks.insert(mark)
          }
        }
      }
    }
    return marks
  }
}

extension SessionState {
  var isNeedsYouState: Bool {
    if case .needsYou = self {
      return true
    }
    return false
  }
}
