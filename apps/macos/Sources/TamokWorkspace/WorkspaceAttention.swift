import AppKit
import Foundation
import TamokClient
import TamokProtocol

/// What `WorkspaceNotifications` watches: every local tab and every session of a live paired host. A loopback
/// host's session that mirrors a local tab is left to that tab, so one agent never notifies twice.
extension Workspace {
  /// The once-a-second sample: every subject, the focused tab, and whether Workspace is the active app.
  func attentionSample() -> AttentionSample {
    pullHostNotificationPreferencesIfChanged()
    return AttentionSample(subjects: attentionSubjects(), focused: selection, active: NSApp?.isActive ?? false)
  }

  func attentionSubjects() -> [AttentionSubject] {
    var subjects: [AttentionSubject] = []
    var shells: [LocalShell] = []
    if let local {
      shells = local.sessions.filter { !local.hasEnded($0) }
      for shell in shells {
        let signal = local.attachment(for: shell.id)?.signals.state
        let state = signal.flatMap { $0 == .unknown ? nil : $0 } ?? loopbackSessionState(for: shell)
        let folder = local.workingDirectory(for: shell)
        let worktreePath = NotificationPreferences.normalizedRepoPath(folder)
        let repoPath = resolvedRepoRoot(forLocalFolder: worktreePath, shell: shell)
        subjects.append(AttentionSubject(
          key: Self.key(for: shell.id),
          state: state,
          worktreePath: worktreePath,
          repoPath: repoPath
        ))
      }
    }
    let loopback = Set(localHosts.map(\.id))
    for host in hosts where host.enabled && host.store.connection.isLive {
      for session in host.store.sessions.values {
        if loopback.contains(host.id), mirrorsLocalTab(session, shells: shells) {
          continue
        }
        let key = HostSessionKey(hostId: host.id, sessionId: session.id)
        subjects.append(AttentionSubject(
          key: key,
          state: session.state,
          worktreePath: session.cwd.map(NotificationPreferences.normalizedRepoPath),
          repoPath: (session.repoRoot ?? session.cwd).map(NotificationPreferences.normalizedRepoPath)
        ))
      }
    }
    return subjects
  }

  private func resolvedRepoRoot(forLocalFolder folder: String, shell: LocalShell) -> String? {
    if let root = loopbackSession(for: shell)?.repoRoot {
      return NotificationPreferences.normalizedRepoPath(root)
    }
    guard let repos = local?.repos else { return nil }
    for repo in repos {
      let normalizedRoot = NotificationPreferences.normalizedRepoPath(repo.id)
      if NotificationPreferences.matchesPathPrefix(normalizedRoot, targetPath: folder) {
        return normalizedRoot
      }
      if repo.worktrees?.contains(where: {
        NotificationPreferences.matchesPathPrefix($0.path, targetPath: folder)
      }) == true {
        return normalizedRoot
      }
    }
    return nil
  }

  /// Resolves the canonical `tamok-host` session identifier for a Workspace tab/session key so
  /// per-tab overrides and one-shot Done pings sync seamlessly to iPhone push notifications.
  func canonicalHostSessionID(for key: HostSessionKey) -> String? {
    if let shell = localShell(key) {
      if let live = loopbackSession(for: shell) {
        return live.id
      }
      return shell.name
    }
    return key.sessionId
  }

  /// Reverse-maps a `tamok-host` session identifier back to its Workspace tab/session key.
  func workspaceKey(forHostSessionID sessionID: String, onHost hostID: String) -> HostSessionKey? {
    if let local {
      for shell in local.sessions where !local.hasEnded(shell) {
        if NotificationPreferences.matchesSessionIdentifier(shell.name, sessionId: sessionID) {
          return Self.key(for: shell.id)
        }
      }
    }
    return HostSessionKey(hostId: hostID, sessionId: sessionID)
  }

  /// Pushes Workspace's scoped repo/worktree/tab notification rules to all live local hosts so iPhone push
  /// follows the exact same rules as macOS desktop alerts.
  func syncNotificationRulesToLocalHosts(_ settings: WorkspaceNotificationSettings) {
    let targets = localHosts
    guard !targets.isEmpty else { return }
    for host in targets {
      let base = host.store.hostSettings?.notificationPreferences ?? .default
      let merged = settings.mergingIntoHostPreferences(base) { [weak self] key in
        guard let self else { return nil }
        if key.hostId == LocalWorkspace.hostID || key.hostId == host.id {
          return canonicalHostSessionID(for: key)
        }
        return nil
      }
      guard merged != base, let change = NotificationRulesEditor.preferencesChange(merged) else { continue }
      notifications?.recordSyncedHostPreferences(merged)
      Task {
        try? await host.connection?.updateSettings([change])
      }
    }
  }

  /// Pulls scoped rules updated on iPhone (or one-shot Done pings disarmed by `tamok-host`) back into Workspace.
  func pullHostNotificationPreferencesIfChanged() {
    guard let notifications, let primary = localHosts.first,
          let remote = primary.store.hostSettings?.notificationPreferences,
          notifications.shouldPullHostPreferences(remote) else { return }
    notifications.recordSyncedHostPreferences(remote)
    notifications.settings.applyingHostPreferences(remote) { [weak self] sid in
      self?.workspaceKey(forHostSessionID: sid, onHost: primary.id)
    }
    notifications.updateBadge()
  }

  /// Updates a global push setting (`pushEnabled`, `pushDone`, `notificationPreferences`) on all live local hosts.
  func updateLocalHostNotificationSettings(_ changes: [SettingChange]) {
    guard !changes.isEmpty else { return }
    for host in localHosts {
      Task {
        try? await host.connection?.updateSettings(changes)
      }
    }
  }

  /// The same matching `loopbackSessionState` uses: the tab's session name, or its folder and agent.
  private func mirrorsLocalTab(_ session: SessionSummary, shells: [LocalShell]) -> Bool {
    shells.contains { shell in
      let name = shell.name
      if session.id == name || session.id.hasSuffix("_" + name) || session.id.hasSuffix(":" + name) {
        return true
      }
      guard let mark = shell.mark, let cwd = session.cwd else { return false }
      let folder = local?.workingDirectory(for: shell) ?? shell.folder
      return LocalWorkspace.normalizedSidebarPath(cwd) == LocalWorkspace.normalizedSidebarPath(folder)
        && AgentIdentity(session: session).mark == mark
    }
  }

  /// The agent's name and a one-line "tab · place" description for a notification. Titles are terminal-supplied
  /// text, so they are made plain and short.
  func attentionWording(for key: HostSessionKey) -> (agent: String, title: String) {
    if let shell = localShell(key) {
      let mark = LocalLiveAgents.shared.mark(for: shell.id) ?? shell.mark
      let agent = mark.map { AgentIdentity(program: $0.rawValue).name } ?? "Terminal"
      let folder = local?.workingDirectory(for: shell) ?? shell.folder
      let place = URL(filePath: folder, directoryHint: .isDirectory).lastPathComponent
      return (agent, Self.line([resolvedLocalTabTitle(for: shell), place]))
    }
    let host = host(key.hostId)
    guard let session = host?.store.sessions[key.sessionId] else { return ("Agent", "") }
    let agent = AgentIdentity(session: session).name
    return (agent, Self.line([session.title, session.branch, host?.identity.name]))
  }

  private static func line(_ parts: [String?]) -> String {
    var seen: Set<String> = []
    let plain = parts.compactMap { part -> String? in
      guard let part else { return nil }
      let text = VTSanitizer.plainText(String(part.prefix(256)))
        .components(separatedBy: .newlines).joined(separator: " ")
        .trimmingCharacters(in: .whitespaces)
      guard !text.isEmpty, seen.insert(text).inserted else { return nil }
      return text
    }
    return String(plain.joined(separator: " · ").prefix(160))
  }

  /// A notification was clicked: Workspace comes forward on that tab, in its repository or worktree.
  func focusAttention(_ key: HostSessionKey) {
    NSApp?.activate()
    bringMainWindowToFront?()
    select(key)
  }

  /// Wires the notifications to this workspace and starts watching.
  func startNotifications(_ notifications: WorkspaceNotifications) {
    self.notifications = notifications
    notifications.describe = { [weak self] key in self?.attentionWording(for: key) ?? ("Agent", "") }
    notifications.focus = { [weak self] key in self?.focusAttention(key) }
    notifications.onRulesChanged = { [weak self] settings in
      self?.syncNotificationRulesToLocalHosts(settings)
    }
    notifications.start { [weak self] in
      self?.attentionSample() ?? AttentionSample(subjects: [], focused: nil, active: false)
    }
  }

  /// Settings → Notifications → Hoist: worktrees with a session that needs the user lead their repository.
  func hoistingNeedsYou(_ groups: [WorktreeGroup]) -> [WorktreeGroup] {
    guard notifications?.settings.hoistNeedsYou == true else { return groups }
    let waiting = { (row: WorktreeRow) in !self.needsYouAgentMarks(in: row.path).isEmpty }
    return Self.hoist(groups, waiting: waiting)
  }

  /// Stable: rows that wait move to the front of their group, and groups with such a row to the front of the list.
  static func hoist(_ groups: [WorktreeGroup], waiting: (WorktreeRow) -> Bool) -> [WorktreeGroup] {
    let sorted = groups.map { group in
      WorktreeGroup(prefix: group.prefix, rows: group.rows.filter(waiting) + group.rows.filter { !waiting($0) })
    }
    let leads = sorted.filter { $0.rows.contains(where: waiting) }
    return leads + sorted.filter { !$0.rows.contains(where: waiting) }
  }
}
