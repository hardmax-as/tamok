import Foundation
import TamokProtocol

/// A paired machine as the inbox sees it (TAM-55).
public nonisolated struct InboxHost: Equatable, Hashable, Identifiable, Sendable {
  public var id: String
  public var name: String

  public init(id: String, name: String) {
    self.id = id
    self.name = name
  }
}

/// One machine's part of the merged inbox: its sessions and repo catalog as its `HostStore` holds them.
public nonisolated struct HostInboxSource: Sendable {
  public var host: InboxHost
  public var sessions: [SessionSummary]
  public var catalog: RepoCatalog?

  public var resources: [String: SessionResourceUsage] = [:]

  public init(host: InboxHost, sessions: [SessionSummary], catalog: RepoCatalog?) {
    self.host = host
    self.sessions = sessions
    self.catalog = catalog
  }
}

/// Every machine's sessions in one list (TAM-55), ready for `InboxLayout`.
public nonisolated struct MergedInbox: Equatable, Sendable {
  /// A row's session as its machine sent it, and that machine.
  public struct Origin: Equatable, Sendable {
    public var hostId: String
    public var session: SessionSummary
  }

  /// Where a merged repo's logo comes from: the first machine that lists it, and its own entry there.
  public struct RepoOrigin: Equatable, Sendable {
    public var hostId: String
    public var repo: RepoEntry
  }

  public var hosts: [InboxHost]
  /// Copies for the layout: each `id` is a `HostSessionKey`, and paths are rewritten where a folder must stay per
  /// machine (`InboxMerge`). Rows show `originals` instead, never these copies.
  public var sessions: [SessionSummary]
  public var catalog: RepoCatalog?
  /// Samples keyed by host and session, like the layout rows.
  public var resources: [String: SessionResourceUsage] = [:]
  public var originals: [String: Origin]
  public var repoOrigins: [String: RepoOrigin]
  /// Every catalog origin for starting work, before worktrees are combined or layout paths are prefixed.
  public var repoStartOrigins: [String: [RepoOrigin]]

  public func origin(of key: String) -> Origin? {
    originals[key]
  }

  public func host(id: String) -> InboxHost? {
    hosts.first { $0.id == id }
  }
}

/// Merges several machines' sessions and repo catalogs (TAM-55). Pure.
///
/// Folders: a repo is one group across machines only when every machine that has it reports the same path and the
/// same name (a checkout at the same place, like `~/dev/tamok` on the laptop and the Mac mini). A path that two
/// machines name differently stays one group per machine: its paths are prefixed with `<hostId>:` in the layout
/// copies, so neither the groups nor their worktrees mix. When groups from different machines end up with the same
/// title, each one that lives on a single machine gets the machine's name: "api · Mac mini".
public nonisolated enum InboxMerge {
  public static func merge(_ sources: [HostInboxSource]) -> MergedInbox {
    let names = repoNames(sources)
    let split = Set(names.filter { Set($0.value.values).count > 1 }.keys)
    var sessions: [SessionSummary] = []
    var resources: [String: SessionResourceUsage] = [:]
    var originals: [String: MergedInbox.Origin] = [:]
    var entries: [String: (entry: RepoEntry, hosts: [String])] = [:]
    var repoOrigins: [String: MergedInbox.RepoOrigin] = [:]
    var repoStartOrigins: [String: [MergedInbox.RepoOrigin]] = [:]
    var asOf: Date?
    for source in sources {
      let hostId = source.host.id
      let prefix = split.isEmpty ? nil : hostId + ":"
      for session in source.sessions {
        let key = HostSessionKey(hostId: hostId, sessionId: session.id).text
        if let usage = source.resources[session.id], usage.processes > usage.unreadable {
          resources[key] = usage
        }
        originals[key] = MergedInbox.Origin(hostId: hostId, session: session)
        sessions.append(layoutCopy(session, key: key, prefix: splitPrefix(session, split, prefix)))
      }
      for repo in source.catalog?.repos ?? [] {
        let copy = split.contains(repo.id) ? prefixed(repo, prefix ?? "") : repo
        if let existing = repoOrigins[copy.id] {
          if existing.repo.logo == nil, repo.logo != nil {
            repoOrigins[copy.id] = MergedInbox.RepoOrigin(hostId: hostId, repo: repo)
          }
        } else {
          repoOrigins[copy.id] = MergedInbox.RepoOrigin(hostId: hostId, repo: repo)
        }
        repoStartOrigins[copy.id, default: []].append(MergedInbox.RepoOrigin(hostId: hostId, repo: repo))
        entries[copy.id] = combine(entries[copy.id], copy, hostId)
      }
      if let date = source.catalog?.asOf {
        asOf = max(asOf ?? date, date)
      }
    }
    addMadeUpEntries(sessions, originals: originals, to: &entries)
    let catalog = entries.isEmpty ? nil : RepoCatalog(
      repos: disambiguated(entries, hosts: sources.map(\.host)).sorted { $0.id < $1.id },
      asOf: asOf ?? Date(timeIntervalSince1970: 0)
    )
    return MergedInbox(
      hosts: sources.map(\.host), sessions: sessions, catalog: catalog, resources: resources, originals: originals,
      repoOrigins: repoOrigins, repoStartOrigins: repoStartOrigins
    )
  }

  /// Every repo path each machine knows (catalog or sessions) and the name it gives it.
  static func repoNames(_ sources: [HostInboxSource]) -> [String: [String: String]] {
    var names: [String: [String: String]] = [:]
    for source in sources {
      for session in source.sessions {
        if let id = FolderLayout.repoID(of: session), names[id]?[source.host.id] == nil {
          names[id, default: [:]][source.host.id] = lastComponent(id)
        }
      }
      for repo in source.catalog?.repos ?? [] {
        names[repo.id, default: [:]][source.host.id] = repo.name
      }
    }
    return names
  }

  private static func splitPrefix(_ session: SessionSummary, _ split: Set<String>, _ prefix: String?) -> String? {
    guard let id = FolderLayout.repoID(of: session), split.contains(id) else { return nil }
    return prefix
  }

  private static func layoutCopy(_ session: SessionSummary, key: String, prefix: String?) -> SessionSummary {
    var copy = session
    copy.id = key
    if let prefix {
      copy.repoRoot = session.repoRoot.map { prefix + $0 }
      copy.cwd = session.cwd.map { prefix + $0 }
    }
    return copy
  }

  private static func prefixed(_ repo: RepoEntry, _ prefix: String) -> RepoEntry {
    var copy = repo
    copy.id = prefix + repo.id
    copy.worktrees = repo.worktrees?.map { WorktreeEntry(path: prefix + $0.path, branch: $0.branch, isMain: $0.isMain) }
    return copy
  }

  /// The same repo from another machine: worktrees joined by path, the latest sighting, git if either says so.
  private static func combine(
    _ existing: (entry: RepoEntry, hosts: [String])?,
    _ repo: RepoEntry,
    _ hostId: String
  ) -> (entry: RepoEntry, hosts: [String]) {
    guard var (entry, hosts) = existing else { return (repo, [hostId]) }
    if !hosts.contains(hostId) {
      hosts.append(hostId)
    }
    if let more = repo.worktrees {
      let known = Set((entry.worktrees ?? []).map(\.path))
      entry.worktrees = (entry.worktrees ?? []) + more.filter { !known.contains($0.path) }
    }
    if let seen = repo.lastSeenAt {
      entry.lastSeenAt = max(entry.lastSeenAt ?? seen, seen)
    }
    if repo.kind == .git {
      entry.kind = .git
    }
    entry.logo = entry.logo ?? repo.logo
    return (entry, hosts)
  }

  /// Repos only sessions name (no catalog entry), so every group can carry a machine suffix when it needs one.
  private static func addMadeUpEntries(
    _ sessions: [SessionSummary],
    originals: [String: MergedInbox.Origin],
    to entries: inout [String: (entry: RepoEntry, hosts: [String])]
  ) {
    let byRepo = Dictionary(grouping: sessions.filter { FolderLayout.repoID(of: $0) != nil }) {
      FolderLayout.repoID(of: $0) ?? ""
    }
    for (id, rows) in byRepo {
      let hosts = rows.compactMap { originals[$0.id]?.hostId }
      if var known = entries[id] {
        known.hosts = Array(Set(known.hosts + hosts)).sorted()
        entries[id] = known
      } else {
        entries[id] = (FolderLayout.madeUp(id: id, from: rows), Array(Set(hosts)).sorted())
      }
    }
  }

  /// Titles that repeat across machines get the machine's name on each group that lives on one machine.
  private static func disambiguated(
    _ entries: [String: (entry: RepoEntry, hosts: [String])],
    hosts: [InboxHost]
  ) -> [RepoEntry] {
    let byName = Dictionary(grouping: entries.values) { $0.entry.name.lowercased() }
    let hostNames = Dictionary(hosts.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    return entries.values.map { value in
      var entry = value.entry
      let sameName = byName[entry.name.lowercased()] ?? []
      let machines = Set(sameName.flatMap(\.hosts))
      if sameName.count > 1, machines.count > 1, value.hosts.count == 1, let name = hostNames[value.hosts[0]] {
        entry.name = "\(entry.name) · \(name)"
      }
      return entry
    }
  }

  static func lastComponent(_ path: String) -> String {
    path.split(separator: "/").last.map(String.init) ?? path
  }
}
