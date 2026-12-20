import Foundation
import TamokProtocol

/// The "By folder" view (TAM-22): repository → worktree, SupaCode-style. Sessions map to a repo by `repoRoot`
/// (the host's worktree → main-repo rule), else by `cwd`; to a worktree by the longest catalog worktree path that
/// contains their `cwd`. Favourite repos come first, then repos where someone waits, then the sort choice. Repos
/// and folders without agents follow as quick entry points.
nonisolated struct FolderLayout {
  let catalog: RepoCatalog?
  let preferences: InboxPreferences
  let order: RowOrder
  /// Every session, pinned ones too: a repo whose only session is pinned is not idle.
  let allSessions: [SessionSummary]

  static let noFolderID = "no-folder"

  func groups(_ sessions: [SessionSummary]) -> [InboxGroup] {
    let known = Dictionary((catalog?.repos ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var byRepo: [String: [SessionSummary]] = [:]
    var loose: [SessionSummary] = []
    for session in sessions {
      if let id = Self.repoID(of: session) {
        byRepo[id, default: []].append(session)
      } else {
        loose.append(session)
      }
    }
    var active = byRepo.map { id, rows in
      repoGroup(repo: known[id] ?? Self.madeUp(id: id, from: rows), rows: rows)
    }
    if !loose.isEmpty {
      active.append(InboxLayout.simple(id: Self.noFolderID, title: "No folder", kind: .noFolder, order.sorted(loose)))
    }
    let busy = Set(allSessions.compactMap(Self.repoID))
    let idle = (catalog?.repos ?? []).filter { !busy.contains($0.id) }
    let favouriteIdle = idle.filter { preferences.favourites.contains($0.id) }
      .map { idleGroup($0) }
    let ordered = (active + favouriteIdle).sorted(by: groupPrecedes)
    let rest = idle.filter { !preferences.favourites.contains($0.id) }.sorted(by: idlePrecedes)
    var result = ordered
    let repos = rest.filter { $0.kind == .git }
    if !repos.isEmpty {
      result.append(container(id: "idle-repos", title: "Repos without agents", kind: .idleRepos, repos))
    }
    let folders = rest.filter { $0.kind != .git }
    if !folders.isEmpty {
      result.append(container(id: "other-folders", title: "Other folders", kind: .otherFolders, folders))
    }
    return result
  }

  static func repoID(of session: SessionSummary) -> String? {
    session.repoRoot ?? session.cwd
  }

  /// A repo the catalog does not list (an older host, or one not seen before): named after its path.
  static func madeUp(id: String, from rows: [SessionSummary]) -> RepoEntry {
    let name = id.split(separator: "/").last.map(String.init) ?? id
    return RepoEntry(id: id, name: name, kind: rows.contains { $0.repoRoot != nil } ? .git : .folder)
  }

  private func repoGroup(repo: RepoEntry, rows: [SessionSummary]) -> InboxGroup {
    var sections: [String: InboxSection] = [:]
    for session in rows {
      let empty = worktree(of: session, in: repo)
      sections[empty.id, default: empty].sessions.append(session)
    }
    let ordered = sections.values.map { section in
      var copy = section
      copy.sessions = order.sorted(section.sessions)
      return copy
    }.sorted { lhs, rhs in
      let (leftTier, rightTier) = (Self.sectionUrgency(lhs), Self.sectionUrgency(rhs))
      if leftTier != rightTier {
        return leftTier < rightTier
      }
      if lhs.isMain != rhs.isMain {
        return lhs.isMain
      }
      guard let left = lhs.sessions.first, let right = rhs.sessions.first else { return lhs.id < rhs.id }
      return order.precedes(left, right)
    }
    return InboxGroup(
      id: "repo:\(repo.id)", title: repo.name, kind: .repo, repo: repo, sections: ordered, idleEntries: [],
      isFavourite: preferences.favourites.contains(repo.id), collapsedByDefault: false
    )
  }

  /// Active/urgent worktrees (`needsYou`, `failed`, `working`) always rank above idle-only worktrees,
  /// and coding-agent worktrees rank above plain idle shell-only worktrees.
  private static func sectionUrgency(_ section: InboxSection) -> Int {
    section.sessions.map(sessionUrgency).min() ?? 4
  }

  private static func sessionUrgency(_ session: SessionSummary) -> Int {
    switch session.state {
    case .needsYou: 0
    case .failed: 1
    case .working: 2
    case .idle, .done, .unknown:
      isPlainShell(session) ? 4 : 3
    }
  }

  private static func isPlainShell(_ session: SessionSummary) -> Bool {
    let agent = session.agent.lowercased()
    return agent == "shell" || agent == "terminal"
  }

  /// The (still empty) section a session belongs to.
  private func worktree(of session: SessionSummary, in repo: RepoEntry) -> InboxSection {
    func section(_ id: String, _ title: String, main: Bool) -> InboxSection {
      InboxSection(id: id, title: title, isMain: main, sessions: [])
    }
    let cwd = session.cwd ?? repo.id
    if let worktrees = repo.worktrees, !worktrees.isEmpty {
      let match = worktrees
        .filter { cwd == $0.path || cwd.hasPrefix($0.path + "/") }
        .max { $0.path.count < $1.path.count }
      if let match {
        let title = match.isMain ? "main" : (match.branch ?? Self.lastComponent(match.path))
        return section(match.path, title, main: match.isMain)
      }
    }
    let inMain = (cwd == repo.id || cwd.hasPrefix(repo.id + "/")) && !cwd.contains("/.claude/worktrees/")
    if inMain {
      return section(repo.id, "main", main: true)
    }
    return section(cwd, session.branch ?? Self.lastComponent(cwd), main: false)
  }

  private func idleGroup(_ repo: RepoEntry) -> InboxGroup {
    InboxGroup(
      id: "repo:\(repo.id)", title: repo.name, kind: .repo, repo: repo, sections: [],
      idleEntries: [IdleRepo(repo: repo, isFavourite: true)], isFavourite: true, collapsedByDefault: false
    )
  }

  private func container(id: String, title: String, kind: InboxGroup.Kind, _ repos: [RepoEntry]) -> InboxGroup {
    InboxGroup(
      id: id, title: title, kind: kind, repo: nil, sections: [],
      idleEntries: repos.map { IdleRepo(repo: $0, isFavourite: false) }, isFavourite: false,
      collapsedByDefault: kind == .otherFolders
    )
  }

  /// Favourites, then groups where someone waits, then groups with agents, then the sort choice.
  private func groupPrecedes(_ lhs: InboxGroup, _ rhs: InboxGroup) -> Bool {
    if lhs.isFavourite != rhs.isFavourite {
      return lhs.isFavourite
    }
    let (leftWaits, rightWaits) = (waits(lhs), waits(rhs))
    if leftWaits != rightWaits {
      return leftWaits
    }
    let (left, right) = (best(lhs), best(rhs))
    switch (left, right) {
    case let (left?, right?):
      if order.sort == .nameAZ {
        let compared = lhs.title.localizedStandardCompare(rhs.title)
        if compared != .orderedSame {
          return compared == .orderedAscending
        }
      }
      return order.precedes(left, right)
    case (.some, nil): return true
    case (nil, .some): return false
    case (nil, nil):
      return idlePrecedes(lhs.repo ?? Self.madeUp(id: lhs.id, from: []), rhs.repo ?? Self.madeUp(id: rhs.id, from: []))
    }
  }

  private func waits(_ group: InboxGroup) -> Bool {
    group.sessions.contains {
      if case .needsYou = $0.state {
        true
      } else {
        false
      }
    }
  }

  /// The group's first row in this sort order: its most recent, most urgent or first-named session.
  private func best(_ group: InboxGroup) -> SessionSummary? {
    group.sessions.min(by: order.precedes)
  }

  /// Idle entries: by name for "Name A–Z", else most recently seen first, then by name.
  private func idlePrecedes(_ lhs: RepoEntry, _ rhs: RepoEntry) -> Bool {
    if order.sort != .nameAZ, lhs.lastSeenAt != rhs.lastSeenAt {
      return (lhs.lastSeenAt ?? .distantPast) > (rhs.lastSeenAt ?? .distantPast)
    }
    let compared = lhs.name.localizedStandardCompare(rhs.name)
    return compared == .orderedSame ? lhs.id < rhs.id : compared == .orderedAscending
  }

  private static func lastComponent(_ path: String) -> String {
    path.split(separator: "/").last.map(String.init) ?? path
  }
}
