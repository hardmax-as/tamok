import Foundation
import Observation
import TamokClient
import TamokProtocol

/// Observable live foreground agent marks detected in attached local terminals, keyed by `LocalShell.id`.
/// Owned by the observation token that reported it so closing an older attachment never clears a newer one.
@Observable
final class LocalLiveAgents {
  static let shared = LocalLiveAgents()

  private var entries: [UUID: Entry] = [:]

  private struct Entry: Equatable {
    let owner: UUID
    let mark: AgentIdentity.Mark
    let isAttached: Bool
  }

  func mark(for shellID: UUID) -> AgentIdentity.Mark? {
    entries[shellID]?.mark
  }

  func set(_ mark: AgentIdentity.Mark?, for shellID: UUID, owner: UUID) {
    if let mark {
      let next = Entry(owner: owner, mark: mark, isAttached: true)
      if entries[shellID] != next {
        entries[shellID] = next
      }
    } else if entries[shellID]?.owner == owner {
      entries.removeValue(forKey: shellID)
    }
  }

  /// Updates the detected live agent for an unmounted shell without overriding an active attached observer.
  func setBackground(_ mark: AgentIdentity.Mark?, for shellID: UUID, owner: UUID) {
    if let existing = entries[shellID], existing.isAttached {
      return
    }
    if let mark {
      let next = Entry(owner: owner, mark: mark, isAttached: false)
      if entries[shellID] != next {
        entries[shellID] = next
      }
    } else if entries[shellID]?.owner == owner {
      entries.removeValue(forKey: shellID)
    }
  }

  /// Removes background entries for shells that are no longer live in the workspace.
  func pruneBackground(keeping liveIDs: Set<UUID>, owner: UUID) {
    for (id, entry) in entries where !entry.isAttached && entry.owner == owner && !liveIDs.contains(id) {
      entries.removeValue(forKey: id)
    }
  }
}

extension LocalWorkspace {
  func rostaInstallation(for shell: LocalShell) -> RostaInstallation? {
    guard shell.effectiveBackend == .rosta, let rosta = rosta?.serving(shell), let identity = shell.socket,
          SocketIdentity(rosta.socketPath(for: shell.name)) == identity
    else { return nil }
    return rosta
  }

  /// Follows the agent conversation title and foreground agent mark a shell's terminal reports while attached
  /// across both Tamok Rosta and zmx sessions.
  func observeTitle(_ shell: LocalShell) {
    guard let view = attachment(for: shell.id) else { return }
    let owner = UUID()
    let handleObservation: (LocalTerminalTitle.Observation) -> Void = { [weak self, weak view] observation in
      guard let self, let view, attachment(for: shell.id) === view else {
        LocalLiveAgents.shared.set(nil, for: shell.id, owner: owner)
        return
      }
      LocalLiveAgents.shared.set(observation.agent, for: shell.id, owner: owner)
      if conversationTitles[shell.id] != observation.title {
        conversationTitles[shell.id] = observation.title
      }
      if let cleaned = LocalConversationTitle.clean(observation.title) {
        recordObservedTitle(cleaned, for: shell.id)
      } else if observation.title == nil, view.titles.knowsForeground {
        recordObservedTitle(nil, for: shell.id)
      }
    }
    if let rosta = rostaInstallation(for: shell) {
      view.titles.observe(shell: shell, rosta: rosta, home: home, environment: environment, changed: handleObservation)
    } else if let installation = installation(for: shell) {
      view.titles.observe(
        shell: shell, backend: installation, home: home, environment: environment, changed: handleObservation
      )
    }
  }

  private static let backgroundAgentProbeOwner = UUID()

  /// Probes live foreground agents and conversation titles for unmounted local sessions so sidebar icons and
  /// unvisited terminal tab names appear immediately after restart before each tab is clicked.
  func refreshUnmountedLiveAgents() async {
    let candidates = sessions.filter { !hasEnded($0) && !agentUnavailable($0) && attachment(for: $0.id) == nil }
    let liveIDs = Set(sessions.filter { !hasEnded($0) && !agentUnavailable($0) }.map(\.id))
    LocalLiveAgents.shared.pruneBackground(keeping: liveIDs, owner: Self.backgroundAgentProbeOwner)
    guard !candidates.isEmpty else { return }

    var rostaGroups: [URL: (rosta: RostaInstallation, targets: [LocalTitleProcess.SocketProbeTarget])] = [:]
    var zmxGroups: [URL: (backend: ZmxInstallation, targets: [LocalTitleProcess.SocketProbeTarget])] = [:]
    var probedIDs: [UUID] = []

    for shell in candidates {
      guard let socket = shell.socket else { continue }
      let target = LocalTitleProcess.SocketProbeTarget(id: shell.id, name: shell.name, socket: socket)
      if let rosta = rostaInstallation(for: shell) {
        rostaGroups[rosta.sessionsDirectory, default: (rosta, [])].targets.append(target)
        probedIDs.append(shell.id)
      } else if let backend = installation(for: shell) {
        var group = zmxGroups[backend.directory] ?? (backend, [])
        group.targets.append(target)
        zmxGroups[backend.directory] = group
        probedIDs.append(shell.id)
      }
    }

    let currentHome = home
    let env = environment
    var detected: [UUID: LocalTitleProcess.BackgroundProbe] = [:]
    for group in rostaGroups.values {
      let rostaProbes = await LocalTitleProcess.batchRostaBackground(
        targets: group.targets, rosta: group.rosta, home: currentHome, environment: env
      )
      detected.merge(rostaProbes) { _, new in new }
    }
    for group in zmxGroups.values {
      let zmxProbes = await LocalTitleProcess.batchZmxBackground(
        targets: group.targets, backend: group.backend, home: currentHome, environment: env
      )
      detected.merge(zmxProbes) { _, new in new }
    }
    guard !Task.isCancelled else { return }
    applyBackgroundProbes(detected, probedIDs: probedIDs)
  }

  /// Applies background probe results for still-unmounted local sessions, updating both agent marks and titles.
  func applyBackgroundProbes(
    _ detected: [UUID: LocalTitleProcess.BackgroundProbe],
    probedIDs: [UUID]
  ) {
    for id in probedIDs {
      let probe = detected[id]
      LocalLiveAgents.shared.setBackground(probe?.agent, for: id, owner: Self.backgroundAgentProbeOwner)
      guard attachment(for: id) == nil else { continue }
      if let cleaned = LocalConversationTitle.clean(probe?.title) {
        if conversationTitles[id] != cleaned {
          conversationTitles[id] = cleaned
        }
        recordObservedTitle(cleaned, for: id)
      }
    }
  }

  func title(for shell: LocalShell) -> String {
    if let custom = shell.customTitle {
      return custom
    }
    if let live = conversationTitles[shell.id], LocalConversationTitle.clean(live) != nil {
      return live
    }
    if let persisted = shell.lastObservedTitle {
      return persisted
    }
    if let live = conversationTitles[shell.id] {
      return live
    }
    return shell.title(in: workingDirectory(for: shell))
  }

  /// Collects searchable titles for all open tabs grouped by folder path.
  func searchTabTitlesByFolder() -> [String: [String]] {
    var result: [String: [String]] = [:]
    for shell in sessions {
      var names = [title(for: shell)]
      if let custom = shell.customTitle {
        names.append(custom)
      }
      if let conversation = conversationTitles[shell.id] {
        names.append(conversation)
      }
      result[shell.folder, default: []].append(contentsOf: names)
    }
    return result
  }

  func searchTabTitles(in folder: String) -> [String] {
    sessions.filter { $0.folder == folder }.flatMap { shell -> [String] in
      var names = [title(for: shell)]
      if let custom = shell.customTitle {
        names.append(custom)
      }
      if let conversation = conversationTitles[shell.id] {
        names.append(conversation)
      }
      return names
    }
  }

  /// Waits until a Workspace window is on screen, then reads the listed checkouts that had file
  /// events since their last read, at most four git processes at a time.
  func refreshChanges(read: @escaping @Sendable (String) async -> LineChanges? = LineChanges.read) async {
    await checkoutRefresh.untilVisible()
    guard !Task.isCancelled else { return }
    let paths = repos.flatMap { ($0.worktrees ?? []).map(\.path) }
    let watcher = checkoutRefresh.watcher
    watcher.watch(paths)
    let (stale, sequence) = watcher.stale(in: paths)
    let listed = Set(paths)
    var next = changes.filter { listed.contains($0.key) }
    if !stale.isEmpty {
      let result = await CheckoutRefresh.read(stale, read: read)
      // A cancelled refresh, such as one replaced after a repository change, never publishes.
      guard !Task.isCancelled else { return }
      for path in stale {
        next[path] = result[path]
      }
      watcher.markRead(stale, at: sequence)
    }
    if changes != next {
      changes = next
    }
  }
}

extension Workspace {
  /// Resolves a local terminal tab title from user override, live observation, live loopback host metadata,
  /// persisted last observed title (for unvisited tabs right after Workspace restart), or folder fallback.
  func resolvedLocalTabTitle(for shell: LocalShell) -> String {
    if let custom = shell.customTitle {
      return custom
    }
    let live = local?.conversationTitles[shell.id]
    if let live, LocalConversationTitle.clean(live) != nil {
      return live
    }
    if let hostTitle = localHostTitle(for: shell) {
      return hostTitle
    }
    if let persisted = shell.lastObservedTitle {
      return persisted
    }
    if let live {
      return live
    }
    return local?.title(for: shell) ?? shell.title
  }

  /// Returns a specific conversation title reported by the loopback host for `shell`, ignoring generic agent names,
  /// the raw session name, and the folder basename.
  func localHostTitle(for shell: LocalShell) -> String? {
    let prefix = shell.effectiveBackend == .rosta ? "keeper:" : "zmx:"
    let exact = prefix + shell.name
    let folderName = URL(filePath: local?.workingDirectory(for: shell) ?? shell.folder).lastPathComponent
    for host in localHosts {
      for session in host.store.sessions.values
        where session.id == exact || session.id.hasPrefix(exact + "~")
      {
        let plain = VTSanitizer.plainText(session.title)
        guard let cleaned = LocalConversationTitle.clean(plain),
              cleaned.caseInsensitiveCompare(shell.name) != .orderedSame,
              cleaned.caseInsensitiveCompare(folderName) != .orderedSame
        else { continue }
        return cleaned
      }
    }
    return nil
  }
}
