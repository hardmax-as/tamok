import Foundation
import Observation
import TamokClient
import TamokProtocol

/// Parsed multi-token query for live sidebar search across repositories, folders, worktrees, open tabs, paired
/// sessions, and past local conversations.
nonisolated struct SidebarSearchQuery: Equatable, Sendable {
  let raw: String
  let tokens: [String]

  init(_ raw: String) {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    self.raw = trimmed
    tokens = Self.tokenize(trimmed)
  }

  var isEmpty: Bool {
    tokens.isEmpty
  }

  /// Every whitespace-separated token must appear in at least one non-empty candidate field.
  func matches(fields: [String?]) -> Bool {
    guard !tokens.isEmpty else { return true }
    let normalized = fields
      .compactMap(\.self)
      .filter { !$0.isEmpty }
      .map(Self.normalize)
    guard !normalized.isEmpty else { return false }
    return tokens.allSatisfy { token in
      normalized.contains { $0.contains(token) }
    }
  }

  private static func tokenize(_ text: String) -> [String] {
    normalize(text)
      .split(whereSeparator: \.isWhitespace)
      .map(String.init)
      .filter { !$0.isEmpty }
  }

  private static func normalize(_ text: String) -> String {
    let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    return folded
      .replacingOccurrences(of: "ø", with: "o")
      .replacingOccurrences(of: "æ", with: "ae")
      .replacingOccurrences(of: "ð", with: "d")
      .replacingOccurrences(of: "þ", with: "th")
      .replacingOccurrences(of: "ß", with: "ss")
  }
}

/// Pure matching helpers for sidebar search across local repos/folders, worktrees, open tabs, paired sessions, and
/// past conversations on disk.
nonisolated enum SidebarSearchMatcher {
  struct PlaceCandidate: Sendable {
    let path: String
    let displayTitle: String
    let defaultTitle: String
    let worktrees: [WorktreeEntry]
  }

  struct TabCandidate: Sendable {
    let title: String
    let customTitle: String?
    let conversationTitle: String?
    let folderPath: String
    let agentName: String?
  }

  @MainActor
  struct OpenTabMatch: Identifiable, Equatable {
    let shell: LocalShell
    let title: String
    let folderName: String
    let agentMark: AgentIdentity.Mark?

    var id: UUID {
      shell.id
    }
  }

  static func matchesPlace(
    _ candidate: PlaceCandidate,
    tabTitlesByFolder: [String: [String]],
    query: SidebarSearchQuery
  ) -> Bool {
    guard !query.isEmpty else { return true }
    if query.matches(fields: [candidate.displayTitle, candidate.defaultTitle, candidate.path]) {
      return true
    }
    if let directTabs = tabTitlesByFolder[candidate.path],
       directTabs.contains(where: { query.matches(fields: [$0, candidate.displayTitle, candidate.path]) })
    {
      return true
    }
    return candidate.worktrees.contains { tree in
      matchesWorktree(
        tree,
        repoTitle: candidate.displayTitle,
        tabTitles: tabTitlesByFolder[tree.path] ?? [],
        query: query
      )
    }
  }

  static func matchesWorktree(
    _ tree: WorktreeEntry,
    repoTitle: String,
    tabTitles: [String],
    query: SidebarSearchQuery
  ) -> Bool {
    guard !query.isEmpty else { return true }
    var fields: [String?] = [tree.branch, tree.path, URL(filePath: tree.path).lastPathComponent, repoTitle]
    fields.append(contentsOf: tabTitles.map(Optional.some))
    return query.matches(fields: fields)
  }

  static func matchesOpenTab(_ candidate: TabCandidate, query: SidebarSearchQuery) -> Bool {
    guard !query.isEmpty else { return false }
    let folderName = URL(filePath: candidate.folderPath).lastPathComponent
    return query.matches(fields: [
      candidate.title,
      candidate.customTitle,
      candidate.conversationTitle,
      folderName,
      candidate.folderPath,
      candidate.agentName,
    ])
  }

  static func matchesPairedSession(
    title: String,
    hostName: String,
    folder: String?,
    branch: String?,
    query: SidebarSearchQuery
  ) -> Bool {
    guard !query.isEmpty else { return true }
    let folderName = folder.map { URL(filePath: $0).lastPathComponent }
    return query.matches(fields: [title, hostName, folder, folderName, branch])
  }

  static func matchingPastConversations(
    _ conversations: [ResumableConversation],
    query: SidebarSearchQuery,
    limit: Int = 8
  ) -> [ResumableConversation] {
    guard !query.isEmpty else { return [] }
    return Array(
      conversations
        .filter { item in
          query.matches(fields: [item.title, item.folderName, item.folder, item.agent.displayName, item.conversationID])
        }
        .prefix(limit)
    )
  }
}

/// Lazy, bounded cache of recent local conversations on disk so sidebar search incurs zero disk I/O until focused.
@MainActor
@Observable
final class SidebarPastSessionSearchModel {
  private(set) var conversations: [ResumableConversation] = []
  private(set) var loading = false
  private(set) var loaded = false
  private var lastLoadedAt: Date?
  private var activeScan: Task<Void, Never>?

  func loadIfNeeded(home: URL, ttl: TimeInterval = 60) {
    if let lastLoadedAt, Date().timeIntervalSince(lastLoadedAt) < ttl, loaded {
      return
    }
    guard activeScan == nil else { return }
    loading = true
    activeScan = Task {
      let scanned = await ResumeConversationScanner(home: home, maxPerAgent: 50).scan()
      guard !Task.isCancelled else { return }
      conversations = scanned
      loaded = true
      loading = false
      lastLoadedAt = Date()
      activeScan = nil
    }
  }

  func reset() {
    activeScan?.cancel()
    activeScan = nil
    loading = false
  }
}

extension Workspace {
  func matchingOpenTabs(for query: SidebarSearchQuery) -> [SidebarSearchMatcher.OpenTabMatch] {
    guard !query.isEmpty, let local else { return [] }
    return local.sessions.compactMap { shell in
      let title = local.title(for: shell)
      let liveMark = LocalLiveAgents.shared.mark(for: shell.id) ?? shell.mark
      let candidate = SidebarSearchMatcher.TabCandidate(
        title: title,
        customTitle: shell.customTitle,
        conversationTitle: local.conversationTitles[shell.id] ?? shell.lastObservedTitle,
        folderPath: shell.folder,
        agentName: liveMark.map(WorktreeRowStatus.agentName)
      )
      guard SidebarSearchMatcher.matchesOpenTab(candidate, query: query) else { return nil }
      return SidebarSearchMatcher.OpenTabMatch(
        shell: shell,
        title: title,
        folderName: URL(filePath: shell.folder).lastPathComponent,
        agentMark: liveMark
      )
    }
  }

  func hasSidebarPlaceMatch(
    in local: LocalWorkspace,
    filter: SidebarWorktreeFilter,
    query: SidebarSearchQuery
  ) -> Bool {
    let arranged = arrangedPlaces
    let tabTitles = local.searchTabTitlesByFolder()
    return (arranged.pinned + arranged.others).contains { path in
      if filter != .all, !placeMatchesFilter(path, in: local, filter: filter) {
        return false
      }
      return placeMatchesQuery(path, in: local, tabTitles: tabTitles, query: query)
    }
  }

  func placeMatchesQuery(
    _ path: String,
    in local: LocalWorkspace,
    tabTitles: [String: [String]],
    query: SidebarSearchQuery
  ) -> Bool {
    let repo = local.repos.first { $0.id == path }
    let defaultTitle = repo?.name ?? URL(filePath: path).lastPathComponent
    let displayTitle = local.repositoryPreferences.displayTitle(for: path, fallback: defaultTitle)
    let candidate = SidebarSearchMatcher.PlaceCandidate(
      path: path,
      displayTitle: displayTitle,
      defaultTitle: defaultTitle,
      worktrees: repo?.worktrees ?? []
    )
    return SidebarSearchMatcher.matchesPlace(candidate, tabTitlesByFolder: tabTitles, query: query)
  }
}

struct SidebarPairedSection: Identifiable {
  let id: String
  let title: String?
  let sessions: [SessionSummary]
}

struct SidebarPairedGroup: Identifiable {
  let id: String
  let title: String
  let sections: [SidebarPairedSection]
}

extension Workspace {
  func filteredPairedGroups(
    in mode: InboxMode,
    inbox: MergedInbox,
    query: SidebarSearchQuery
  ) -> [SidebarPairedGroup] {
    let raw = groups(in: mode, inbox: inbox)
    guard !query.isEmpty else {
      return raw.map { group in
        SidebarPairedGroup(
          id: group.id,
          title: group.title,
          sections: group.sections.map { SidebarPairedSection(id: $0.id, title: $0.title, sessions: $0.sessions) }
        )
      }
    }
    return raw.compactMap { group in
      let sections = group.sections.compactMap { section -> SidebarPairedSection? in
        let matched = section.sessions.filter { row in
          let hostName = HostSessionKey(row.id).flatMap { inbox.host(id: $0.hostId)?.name } ?? ""
          return SidebarSearchMatcher.matchesPairedSession(
            title: VTSanitizer.plainText(row.title),
            hostName: hostName,
            folder: row.cwd ?? row.repoRoot,
            branch: section.title ?? row.branch,
            query: query
          )
        }
        return matched.isEmpty ? nil : SidebarPairedSection(id: section.id, title: section.title, sessions: matched)
      }
      return sections.isEmpty ? nil : SidebarPairedGroup(id: group.id, title: group.title, sections: sections)
    }
  }
}
