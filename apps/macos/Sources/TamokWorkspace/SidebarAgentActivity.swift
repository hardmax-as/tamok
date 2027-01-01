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
    if sessions.contains(where: { $0.sidebarState == .working }) {
      return true
    }
    guard let local else { return false }
    let target = LocalWorkspace.normalizedSidebarPath(path)
    return local.sessions.contains { shell in
      guard !local.hasEnded(shell), !local.agentUnavailable(shell) else { return false }
      let matches = LocalWorkspace.normalizedSidebarPath(shell.folder) == target
        || LocalWorkspace.normalizedSidebarPath(local.workingDirectory(for: shell)) == target
      return matches && sidebarState(for: shell) == .working
    }
  }

  /// What the sidebar shows for a local tab: its live state, except that a finished main turn still counts as
  /// working while the loopback host reports subagents at work in the same session.
  func sidebarState(for shell: LocalShell) -> SessionState? {
    sidebarState(for: shell, loopback: loopbackSession(for: shell))
  }

  /// `loopback` is `loopbackSession(for: shell)`, looked up once by the caller.
  private func sidebarState(for shell: LocalShell, loopback: SessionSummary?) -> SessionState? {
    let state = resolvedLocalState(for: shell, loopback: loopback)
    return SessionSummary.subagentsKeepWorking(state) && loopback?.hasBackgroundActivity == true ? .working : state
  }

  /// A local tab's live state: its own OSC signals first (Claude emits them), else the loopback host's adapter state
  /// for the same Rosta/zmx session (Gemini `agy`, whose host `cwd` may differ from the tab's folder).
  func resolvedLocalState(for shell: LocalShell) -> SessionState? {
    resolvedLocalState(for: shell, loopback: loopbackSession(for: shell))
  }

  private func resolvedLocalState(
    for shell: LocalShell,
    loopback: @autoclosure () -> SessionSummary?
  ) -> SessionState? {
    if let signalState = local?.attachment(for: shell.id)?.signals.state, signalState != .unknown {
      return signalState
    }
    return loopback()?.state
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
        guard matchesFolder || matchesWorking else { continue }
        let loopback = loopbackSession(for: shell)
        guard let state = sidebarState(for: shell, loopback: loopback), predicate(state) else { continue }
        let detected = LocalLiveAgents.shared.mark(for: shell.id)
        let hosted = loopback.map { AgentIdentity(session: $0).mark }
        if let mark = detected ?? (local.canStart ? shell.mark : nil) ?? hosted,
           [.claude, .codex, .opencode, .gemini, .pi, .kimi].contains(mark)
        {
          marks.insert(mark)
        }
      }
    }
    let checkouts = knownCheckouts
    for path in paths {
      for host in localHosts {
        for session in CheckoutActivity.sessions(host.store.sessions.values, for: path, among: checkouts)
          where predicate(session.sidebarState)
        {
          let mark = AgentIdentity(session: session).mark
          if [.claude, .codex, .opencode, .gemini, .pi, .kimi].contains(mark) {
            marks.insert(mark)
          }
        }
      }
    }
    return marks
  }
}

extension SessionSummary {
  /// The session's state for the sidebar ring: working while the host reports subagents at work after the main
  /// agent ended its turn. A prompt that needs the user or a failure still shows as such.
  var sidebarState: SessionState {
    Self.subagentsKeepWorking(state) && hasBackgroundActivity ? .working : state
  }

  /// Subagents at work, or background shells that outlived the main turn: the ring keeps turning, input is open.
  var hasBackgroundActivity: Bool {
    hasActiveSubagents || backgroundWork == true
  }

  /// Whether running subagents turn `state` into working: only when the main agent has merely stopped.
  static func subagentsKeepWorking(_ state: SessionState?) -> Bool {
    switch state {
    case .idle, .done, .unknown, nil: true
    case .working, .needsYou, .failed: false
    }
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
