import Foundation
import TamokProtocol

// MARK: - Navigation modes and sort (TAM-22, TAM-43)

/// How the inbox groups sessions. Remembered per device.
public nonisolated enum InboxMode: String, CaseIterable, Sendable {
  /// By status: needs you → failed → working → done → idle (the phase 1 default).
  case status
  /// By folder: repository → worktree, like SupaCode's sidebar, with idle repos as quick entry points.
  case folder
  /// By last activity: last 15 min / earlier today / yesterday / older.
  case recent
  /// By machine → multiplexer session (TAM-55): one group per paired machine.
  case machine

  /// By agent program across all paired machines.
  case agent

  public var label: String {
    switch self {
    case .status: "Status"
    case .folder: "Folders"
    case .recent: "Recent"
    case .machine: "Hosts"
    case .agent: "Agents"
    }
  }
}

/// The order inside groups, and of the folder groups themselves. Remembered per device.
public nonisolated enum InboxSort: String, CaseIterable, Sendable {
  case lastActive
  case needsYouFirst
  case nameAZ
  case mostCPU
  case mostMemory

  public static let defaultOrder = InboxSort.lastActive

  public var label: String {
    switch self {
    case .lastActive: "Last active"
    case .needsYouFirst: "Needs you first"
    case .nameAZ: "Name A–Z"
    case .mostCPU: "Most CPU"
    case .mostMemory: "Most memory"
    }
  }
}

public nonisolated struct InboxPreferences: Equatable, Sendable {
  public var mode: InboxMode
  public var sort: InboxSort
  /// Pinned session ids: a group at the top in every mode.
  public var pinned: Set<String>
  /// Favourite repo ids (`RepoEntry.id`): on top in the folder view.
  public var favourites: Set<String>
  /// Only sessions that are active right now (`InboxActivity`), in every mode; groups left empty drop out.
  public var activeOnly: Bool

  public init(
    mode: InboxMode = .status,
    sort: InboxSort = .defaultOrder,
    pinned: Set<String> = [],
    favourites: Set<String> = [],
    activeOnly: Bool = false
  ) {
    self.mode = mode
    self.sort = sort
    self.pinned = pinned
    self.favourites = favourites
    self.activeOnly = activeOnly
  }
}

// MARK: - Groups

/// One collapsible group of the inbox.
public nonisolated struct InboxGroup: Identifiable, Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    case pinned
    case status
    case recent
    case agent
    /// A repository or folder with sessions, or a favourite one without.
    case repo
    /// Sessions that name no folder at all.
    case noFolder
    /// Git repositories without agents, as quick entry points.
    case idleRepos
    /// Folders outside git without agents; collapsed by default.
    case otherFolders
    /// One paired machine, its sessions by multiplexer session (TAM-55).
    case machine
    /// Sessions the user parked or snoozed (TAM-138), last in every mode and collapsed by default.
    case parked
  }

  public var id: String
  public var title: String
  public var kind: Kind
  /// The repository or folder, for `.repo` groups (from the host's catalog, or made up from a session's path).
  public var repo: RepoEntry?
  /// Rows by worktree in the folder view; one untitled section elsewhere.
  public var sections: [InboxSection]
  /// Repos and folders without agents.
  public var idleEntries: [IdleRepo]
  public var isFavourite: Bool
  public var collapsedByDefault: Bool

  public var sessions: [SessionSummary] {
    sections.flatMap(\.sessions)
  }

  /// "1 waiting · 3 working · 5 agents", "No agents", "2 repos".
  public var counts: String {
    switch kind {
    case .idleRepos: return InboxLayout.plural(idleEntries.count, "repo")
    case .otherFolders: return InboxLayout.plural(idleEntries.count, "folder")
    default: break
    }
    let sessions = sessions
    guard !sessions.isEmpty else { return "No agents" }
    var parts: [String] = []
    let waiting = sessions.count {
      if case .needsYou = $0.state {
        true
      } else {
        false
      }
    }
    let working = sessions.count { $0.state == .working }
    let failed = sessions.count { $0.state == .failed }
    if waiting > 0 {
      parts.append("\(waiting) waiting")
    }
    if working > 0 {
      parts.append("\(working) working")
    }
    if failed > 0 {
      parts.append("\(failed) failed")
    }
    parts.append(InboxLayout.plural(sessions.count, "agent"))
    return parts.joined(separator: " · ")
  }
}

/// Rows under one worktree (folder view), or all rows of a group (`title` nil).
public nonisolated struct InboxSection: Identifiable, Equatable, Sendable {
  public var id: String
  public var title: String?
  public var isMain: Bool
  public var sessions: [SessionSummary]
}

/// A repo or folder with no agent running: "No agents · start in main · 2 worktrees".
public nonisolated struct IdleRepo: Identifiable, Equatable, Sendable {
  public var repo: RepoEntry
  public var isFavourite: Bool

  public var id: String {
    repo.id
  }

  public var worktreeCount: Int {
    repo.worktrees?.count ?? 0
  }

  public var summary: String {
    let start = repo.kind == .git ? "No agents · start in main" : "No agents · start here"
    return worktreeCount > 1 ? "\(start) · \(worktreeCount) worktrees" : start
  }
}

// MARK: - Layout

/// Turns the session list, the host's repo catalog and this device's preferences into inbox groups. Pure.
public nonisolated enum InboxLayout {
  /// `hosts`: the paired machines in order, for the machine view; session ids are then `HostSessionKey`s.
  public static func make(
    sessions: [SessionSummary],
    catalog: RepoCatalog?,
    preferences: InboxPreferences,
    now: Date,
    hosts: [InboxHost] = [],
    resources: [String: SessionResourceUsage] = [:],
    calendar: Calendar = .current
  ) -> [InboxGroup] {
    let order = RowOrder(sort: preferences.sort, now: now, resources: resources)
    let sessions = preferences.activeOnly ? sessions.filter(InboxActivity.isActive) : sessions
    // A parked or snoozed session leaves every other group, pinned included, until the agent needs the user.
    let parked = sessions.filter { $0.parking?.hides($0.state, at: now) == true }
    let shown = sessions.filter { $0.parking?.hides($0.state, at: now) != true }
    let pinned = order.sorted(shown.filter { preferences.pinned.contains($0.id) })
    let rest = shown.filter { !preferences.pinned.contains($0.id) }
    var groups: [InboxGroup] = []
    if !pinned.isEmpty {
      groups.append(simple(id: "pinned", title: "Pinned", kind: .pinned, pinned))
    }
    switch preferences.mode {
    case .status:
      groups += byStatus(rest, order: order)
    case .recent:
      groups += byRecent(rest, order: order, now: now, calendar: calendar)
    case .folder:
      groups += FolderLayout(
        catalog: catalog, preferences: preferences, order: order, allSessions: sessions
      ).groups(rest)
    case .agent:
      let buckets = Dictionary(grouping: rest) { AgentIdentity(program: $0.agent).name }
      groups += buckets.sorted { $0.key < $1.key }.map { name, rows in
        simple(id: "agent-\(name)", title: name, kind: .agent, order.sorted(rows))
      }
    case .machine:
      groups += MachineLayout(hosts: hosts, order: order).groups(rest)
    }
    if !parked.isEmpty {
      var group = simple(id: "parked", title: "Parked", kind: .parked, order.sorted(parked))
      group.collapsedByDefault = true
      groups.append(group)
    }
    // The filter leaves no idle entry points, and no favourite repo or machine without a matching session.
    return preferences.activeOnly ? groups.filter { !$0.sessions.isEmpty } : groups
  }

  /// A group is collapsed when its default says so, unless the user toggled it (one stored set for both ways).
  public static func isCollapsed(id: String, collapsedByDefault: Bool, toggled: Set<String>) -> Bool {
    collapsedByDefault != toggled.contains(id)
  }

  static let statusTitles = ["Needs you", "Failed", "Working", "Done", "Idle", "Unknown"]

  static func byStatus(_ sessions: [SessionSummary], order: RowOrder) -> [InboxGroup] {
    let buckets = Dictionary(grouping: sessions) { InboxOrder.rank($0.state) }
    return statusTitles.enumerated().compactMap { rank, title in
      guard let rows = buckets[rank], !rows.isEmpty else { return nil }
      return simple(id: "status-\(title)", title: title, kind: .status, order.sorted(rows))
    }
  }

  static let recentTitles = ["Last 15 min", "Last hour", "Earlier today", "Yesterday", "Older"]

  static func byRecent(_ sessions: [SessionSummary], order: RowOrder, now: Date, calendar: Calendar) -> [InboxGroup] {
    let buckets = Dictionary(grouping: sessions) { session -> Int in
      let time = order.activity(session)
      let seconds = now.timeIntervalSince(time)
      if seconds < 15 * 60 {
        return 0
      }
      if seconds < 3600 {
        return 1
      }
      if calendar.isDate(time, inSameDayAs: now) {
        return 2
      }
      if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
         calendar.isDate(time, inSameDayAs: yesterday)
      {
        return 3
      }
      return 4
    }
    return recentTitles.enumerated().compactMap { index, title in
      guard let rows = buckets[index], !rows.isEmpty else { return nil }
      return simple(id: "recent-\(index)", title: title, kind: .recent, order.sorted(rows))
    }
  }

  static func simple(id: String, title: String, kind: InboxGroup.Kind, _ rows: [SessionSummary]) -> InboxGroup {
    InboxGroup(
      id: id, title: title, kind: kind, repo: nil,
      sections: [InboxSection(id: id, title: nil, isMain: false, sessions: rows)],
      idleEntries: [], isFavourite: false, collapsedByDefault: false
    )
  }

  static func plural(_ count: Int, _ noun: String) -> String {
    "\(count) \(noun)\(count == 1 ? "" : "s")"
  }
}

/// Row order for one sort choice. Working and waiting sessions count as active now, as their rows say.
nonisolated struct RowOrder {
  let sort: InboxSort
  let now: Date
  let resources: [String: SessionResourceUsage]

  func activity(_ session: SessionSummary) -> Date {
    switch session.state {
    case .working, .needsYou: now
    case .idle, .done, .failed, .unknown: ActivityTimeFormat.lastActivity(of: session)
    }
  }

  func sorted(_ sessions: [SessionSummary]) -> [SessionSummary] {
    sessions.sorted(by: precedes)
  }

  func precedes(_ lhs: SessionSummary, _ rhs: SessionSummary) -> Bool {
    if let selected = selectedOrder(lhs, rhs) {
      return selected
    }
    let (left, right) = (activity(lhs), activity(rhs))
    if left != right {
      return left > right
    }
    let (leftReal, rightReal) = (ActivityTimeFormat.lastActivity(of: lhs), ActivityTimeFormat.lastActivity(of: rhs))
    if leftReal != rightReal {
      return leftReal > rightReal
    }
    return lhs.id < rhs.id
  }

  private func selectedOrder(_ lhs: SessionSummary, _ rhs: SessionSummary) -> Bool? {
    switch sort {
    case .lastActive:
      return nil
    case .needsYouFirst:
      let (left, right) = (InboxOrder.rank(lhs.state), InboxOrder.rank(rhs.state))
      return left == right ? nil : left < right
    case .nameAZ:
      let compared = lhs.title.localizedStandardCompare(rhs.title)
      return compared == .orderedSame ? nil : compared == .orderedAscending
    case .mostCPU:
      return descending(resources[lhs.id]?.cpuPercent, resources[rhs.id]?.cpuPercent)
    case .mostMemory:
      return descending(resources[lhs.id]?.memoryBytes, resources[rhs.id]?.memoryBytes)
    }
  }

  /// Equal or absent on both sides falls through to activity and then session id.
  private func descending<T: Comparable>(_ left: T?, _ right: T?) -> Bool? {
    guard left != right else { return nil }
    guard let left else { return false }
    guard let right else { return true }
    return left > right
  }
}

/// Persisted string sets (pinned sessions, favourite repos, toggled groups) as one `@AppStorage` string.
public nonisolated enum StoredSet {
  static let separator: Character = "\u{1F}"

  public static func decode(_ stored: String) -> Set<String> {
    Set(stored.split(separator: separator).map(String.init).filter { !$0.isEmpty })
  }

  public static func encode(_ set: Set<String>) -> String {
    set.sorted().joined(separator: String(separator))
  }

  /// `stored` with `value` added when absent, removed when present.
  public static func toggled(_ value: String, in stored: String) -> String {
    var set = decode(stored)
    if set.remove(value) == nil {
      set.insert(value)
    }
    return encode(set)
  }
}
