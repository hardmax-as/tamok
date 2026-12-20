import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

/// Navigation modes, pinned sessions, favourite repos and the sort control (TAM-22, TAM-43).
@Suite(.timeLimit(.minutes(5)))
struct InboxLayoutTests {
  static let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Oslo") ?? .current
    return calendar
  }()

  /// 2026-11-28 10:30 in Oslo.
  static let now = Date(timeIntervalSince1970: 1_795_858_200)

  static func session(
    _ id: String, _ state: SessionState = .idle, ago: TimeInterval, repo: String? = nil, cwd: String? = nil,
    title: String? = nil
  ) -> SessionSummary {
    var session = SessionSummary(
      id: id, title: title ?? id, agent: "claude", source: "zmx", cwd: cwd ?? repo, state: state,
      statusSource: .hook, updatedAt: now, repoRoot: repo
    )
    // `updatedAt` is now for every session (a metadata write); only the last activity tells them apart.
    session.inboxRow = InboxRow(lastActivityAt: now.addingTimeInterval(-ago))
    return session
  }

  static let shop = "/dev/shop"
  static let api = "/dev/api"

  static let catalog = RepoCatalog(repos: [
    RepoEntry(id: shop, name: "shop", kind: .git, worktrees: [
      WorktreeEntry(path: shop, branch: "main", isMain: true),
      WorktreeEntry(path: "/wt/shop/feat-auth", branch: "feat/auth", isMain: false),
    ]),
    RepoEntry(id: api, name: "api", kind: .git, worktrees: [WorktreeEntry(path: api, branch: "main", isMain: true)]),
    RepoEntry(id: "/dev/zebra", name: "zebra", kind: .git, worktrees: [
      WorktreeEntry(path: "/dev/zebra", branch: "main", isMain: true),
      WorktreeEntry(path: "/wt/zebra/x", branch: "x", isMain: false),
    ], lastSeenAt: now.addingTimeInterval(-86400)),
    RepoEntry(id: "/dev/alpha", name: "alpha", kind: .git, lastSeenAt: now.addingTimeInterval(-3 * 86400)),
    RepoEntry(id: "/docs/Notes", name: "Notes", kind: .folder),
  ], asOf: now)

  static let sessions = [
    session("ask", .needsYou(reason: .question), ago: 600, repo: api, title: "Pick a cache"),
    session("work", .working, ago: 5, repo: shop, cwd: "/wt/shop/feat-auth/src", title: "Auth middleware"),
    session("idle", .idle, ago: 7200, repo: shop, title: "Billing"),
    session("old", .done, ago: 3 * 86400, repo: shop, title: "Archive"),
    session("loose", .idle, ago: 26 * 3600, cwd: "/Users/x/scratch", title: "Loose folder"),
    session("nowhere", .failed, ago: 120, title: "No folder at all"),
  ]

  func layout(
    _ mode: InboxMode,
    sort: InboxSort = .lastActive,
    pinned: Set<String> = [],
    favourites: Set<String> = [],
    sessions: [SessionSummary] = Self.sessions,
    catalog: RepoCatalog? = Self.catalog
  ) -> [InboxGroup] {
    InboxLayout.make(
      sessions: sessions, catalog: catalog,
      preferences: InboxPreferences(mode: mode, sort: sort, pinned: pinned, favourites: favourites),
      now: Self.now, calendar: Self.calendar
    )
  }

  // MARK: - By status

  @Test func byStatusKeepsThePhaseOneOrder() {
    let groups = layout(.status)
    #expect(groups.map(\.title) == ["Needs you", "Failed", "Working", "Done", "Idle"])
    #expect(groups.last?.sessions.map(\.id) == ["idle", "loose"])
  }

  // MARK: - By folder

  @Test func byFolderGroupsRepoThenWorktreeWithTheWaitingRepoOnTop() {
    let groups = layout(.folder)
    #expect(groups.map(\.title) == ["api", "shop", "No folder", "scratch", "Repos without agents", "Other folders"])
    let shop = groups[1]
    // Active/working linked worktree rises above idle-only main checkout.
    #expect(shop.sections.map(\.title) == ["feat/auth", "main"])
    #expect(shop.sections.map(\.isMain) == [false, true])
    #expect(shop.sections[0].sessions.map(\.id) == ["work"])
    #expect(shop.sections[1].sessions.map(\.id) == ["idle", "old"])
    #expect(shop.counts == "1 working · 3 agents")
    #expect(groups[0].counts == "1 waiting · 1 agent")
  }

  @Test func idleReposAreQuickEntryPointsAndOtherFoldersStartCollapsed() {
    let groups = layout(.folder)
    let idle = groups.first { $0.kind == .idleRepos }
    #expect(idle?.idleEntries.map(\.repo.name) == ["zebra", "alpha"], "most recently seen first")
    #expect(idle?.idleEntries.first?.worktreeCount == 2)
    #expect(idle?.idleEntries.first?.summary == "No agents · start in main · 2 worktrees")
    #expect(idle?.counts == "2 repos")
    let other = groups.first { $0.kind == .otherFolders }
    #expect(other?.idleEntries.map(\.repo.name) == ["Notes"])
    #expect(other?.collapsedByDefault == true && idle?.collapsedByDefault == false)
  }

  @Test func favouriteReposArePinnedOnTopEvenWhenIdle() {
    let groups = layout(.folder, favourites: ["/dev/alpha", Self.shop])
    #expect(groups.prefix(3).map(\.title) == ["shop", "alpha", "api"])
    #expect(groups[0].isFavourite && groups[1].isFavourite)
    #expect(groups[1].idleEntries.map(\.repo.name) == ["alpha"])
    #expect(groups.first { $0.kind == .idleRepos }?.idleEntries.map(\.repo.name) == ["zebra"])
  }

  @Test func withoutACatalogSessionsStillGroupByRepoAndCwd() {
    let groups = layout(.folder, catalog: nil)
    #expect(groups.map(\.title) == ["api", "shop", "No folder", "scratch"])
    // No worktree list: working subfolder still rises above idle-only main checkout.
    #expect(groups[1].sections.map(\.title) == ["src", "main"])
  }

  // MARK: - Recent

  @Test func recentBucketsUseLastActivityNeverUpdatedAt() {
    let groups = layout(.recent)
    // Empty buckets ("Last hour") are left out.
    #expect(groups.map(\.title) == ["Last 15 min", "Earlier today", "Yesterday", "Older"])
    // Working and waiting count as now, as their rows say.
    #expect(groups[0].sessions.map(\.id) == ["work", "ask", "nowhere"])
    #expect(groups[1].sessions.map(\.id) == ["idle"])
    #expect(groups[2].sessions.map(\.id) == ["loose"])
    #expect(groups[3].sessions.map(\.id) == ["old"])
  }

  // MARK: - Pinned

  @Test func pinnedSessionsLeadEveryModeAndAppearOnce() {
    for mode in InboxMode.allCases {
      let groups = layout(mode, pinned: ["old", "gone"])
      #expect(groups.first?.kind == .pinned, "\(mode)")
      #expect(groups.first?.sessions.map(\.id) == ["old"])
      #expect(groups.dropFirst().flatMap(\.sessions).allSatisfy { $0.id != "old" })
    }
  }

  @Test func aRepoWhoseOnlySessionIsPinnedIsNotIdle() {
    let groups = layout(.folder, pinned: ["ask"])
    #expect(groups.first { $0.kind == .idleRepos }?.idleEntries.map(\.repo.name) == ["zebra", "alpha"])
  }

  // MARK: - Sort (TAM-43)

  @Test func sortOrdersRowsInsideGroups() {
    let shop = { (sort: InboxSort) in layout(.folder, sort: sort).first { $0.title == "shop" }?.sessions.map(\.id) }
    #expect(shop(.lastActive) == ["work", "idle", "old"])
    #expect(layout(.status, sort: .nameAZ).last?.sessions.map(\.title) == ["Billing", "Loose folder"])
    let pinned = layout(.status, sort: .needsYouFirst, pinned: ["idle", "ask", "work"]).first?.sessions.map(\.id)
    #expect(pinned == ["ask", "work", "idle"])
    #expect(layout(.status, sort: .lastActive, pinned: ["idle", "ask", "work"]).first?.sessions.map(\.id)
      == ["work", "ask", "idle"])
  }

  @Test func sortOrdersFolderGroupsButWaitingAndFavouritesStayOnTop() {
    #expect(layout(.folder, sort: .nameAZ).prefix(4).map(\.title) == ["api", "No folder", "scratch", "shop"])
    let groups = layout(.folder, sort: .lastActive, favourites: ["/Users/x/scratch"])
    #expect(groups.prefix(4).map(\.title) == ["scratch", "api", "shop", "No folder"])
    #expect(layout(.folder, sort: .needsYouFirst).prefix(4).map(\.title) == ["api", "No folder", "shop", "scratch"])
    #expect(layout(.folder, sort: .nameAZ).first { $0.kind == .idleRepos }?.idleEntries.map(\.repo.name)
      == ["alpha", "zebra"])
  }

  @Test func theSortControlKnowsItsDefault() {
    #expect(InboxSort.defaultOrder == .lastActive)
    #expect(InboxSort.allCases.map(\.label) == [
      "Last active",
      "Needs you first",
      "Name A–Z",
      "Most CPU",
      "Most memory",
    ])
    #expect(InboxMode.allCases.map(\.label) == ["Status", "Folders", "Recent", "Hosts", "Agents"])
  }

  // MARK: - Stored preferences

  @Test func storedSetsRoundTripAndIgnoreJunk() {
    let set: Set = ["/dev/shop", "zmx:supa-1", "a\u{1F}b"]
    #expect(StoredSet.decode(StoredSet.encode(set)) == set.subtracting(["a\u{1F}b"]).union(["a", "b"]))
    #expect(StoredSet.decode("") == [])
    #expect(StoredSet.toggled("x", in: StoredSet.encode(["y"])) == StoredSet.encode(["x", "y"]))
    #expect(StoredSet.toggled("x", in: StoredSet.encode(["x", "y"])) == StoredSet.encode(["y"]))
  }

  @Test func collapsedStateFollowsTheDefaultUnlessToggled() {
    #expect(InboxLayout.isCollapsed(id: "other-folders", collapsedByDefault: true, toggled: []))
    #expect(!InboxLayout.isCollapsed(id: "other-folders", collapsedByDefault: true, toggled: ["other-folders"]))
    #expect(InboxLayout.isCollapsed(id: "repo:/dev/shop", collapsedByDefault: false, toggled: ["repo:/dev/shop"]))
  }
}
