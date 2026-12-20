import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

/// One inbox across machines (TAM-55): namespaced ids, folders merged only where path and name match, titles
/// that say which machine, and the "By machine" view.
@Suite(.timeLimit(.minutes(5)))
struct InboxMergeTests {
  static let now = InboxLayoutTests.now
  static let laptop = InboxHost(id: "mbp", name: "MacBook Pro")
  static let mini = InboxHost(id: "mini", name: "Mac mini")

  static func session(
    _ id: String,
    _ state: SessionState = .idle,
    repo: String?,
    cwd: String? = nil,
    source: String = "zmx"
  ) -> SessionSummary {
    var session = InboxLayoutTests.session(id, state, ago: 60, repo: repo, cwd: cwd)
    session.source = source
    return session
  }

  static func catalog(_ repos: [RepoEntry]) -> RepoCatalog {
    RepoCatalog(repos: repos, asOf: now)
  }

  static func repo(_ path: String, _ name: String, worktrees: [String] = []) -> RepoEntry {
    RepoEntry(
      id: path, name: name, kind: .git,
      worktrees: [WorktreeEntry(path: path, branch: "main", isMain: true)]
        + worktrees.map { WorktreeEntry(path: $0, branch: "wt", isMain: false) }
    )
  }

  func folders(_ merged: MergedInbox) -> [InboxGroup] {
    InboxLayout.make(
      sessions: merged.sessions, catalog: merged.catalog, preferences: InboxPreferences(mode: .folder),
      now: Self.now, hosts: merged.hosts, calendar: InboxLayoutTests.calendar
    ).filter { $0.kind == .repo }
  }

  @Test func theSameSessionIdOnTwoMachinesStaysTwoRows() {
    let merged = InboxMerge.merge([
      HostInboxSource(host: Self.laptop, sessions: [Self.session("fixture:auth", repo: nil)], catalog: nil),
      HostInboxSource(host: Self.mini, sessions: [Self.session("fixture:auth", .working, repo: nil)], catalog: nil),
    ])
    #expect(merged.sessions.map(\.id).sorted() == ["mbp/fixture:auth", "mini/fixture:auth"])
    #expect(merged.origin(of: "mini/fixture:auth")?.hostId == "mini")
    #expect(merged.origin(of: "mini/fixture:auth")?.session.id == "fixture:auth", "rows show the host's own id")
    #expect(merged.origin(of: "mini/fixture:auth")?.session.state == .working)
    let status = InboxLayout.make(
      sessions: merged.sessions, catalog: nil, preferences: InboxPreferences(), now: Self.now
    )
    #expect(status.flatMap(\.sessions).count == 2)
  }

  @Test func aRepoAtTheSamePathWithTheSameNameIsOneGroup() throws {
    let merged = InboxMerge.merge([
      HostInboxSource(
        host: Self.laptop, sessions: [Self.session("a", repo: "/dev/shop")],
        catalog: Self.catalog([Self.repo("/dev/shop", "shop", worktrees: ["/wt/shop/x"])])
      ),
      HostInboxSource(
        host: Self.mini, sessions: [Self.session("b", .working, repo: "/dev/shop")],
        catalog: Self.catalog([Self.repo("/dev/shop", "shop", worktrees: ["/wt/shop/y"])])
      ),
    ])
    let groups = folders(merged)
    #expect(groups.map(\.title) == ["shop"])
    #expect(groups.first?.sessions.map(\.id).sorted() == ["mbp/a", "mini/b"])
    let entry = try #require(merged.catalog?.repos.first { $0.id == "/dev/shop" })
    #expect(entry.worktrees?.map(\.path) == ["/dev/shop", "/wt/shop/x", "/wt/shop/y"], "worktrees joined by path")
    #expect(merged.repoOrigins["/dev/shop"]?.hostId == "mbp", "the logo comes from the first machine")
  }

  @Test func repoOriginPrefersTheMachineThatAnnouncesALogo() {
    let logo = RepoLogoInfo(hash: "0123456789abcdef", contentType: "image/png", byteCount: 64)
    var withLogo = Self.repo("/dev/shop", "shop")
    withLogo.logo = logo
    let merged = InboxMerge.merge([
      HostInboxSource(
        host: Self.laptop, sessions: [],
        catalog: Self.catalog([Self.repo("/dev/shop", "shop")])
      ),
      HostInboxSource(
        host: Self.mini, sessions: [],
        catalog: Self.catalog([withLogo])
      ),
    ])
    #expect(merged.catalog?.repos.first?.logo == logo)
    #expect(merged.repoOrigins["/dev/shop"]?.hostId == "mini")
    #expect(merged.repoOrigins["/dev/shop"]?.repo.logo == logo)
  }

  @Test func theSamePathWithDifferentNamesStaysPerMachine() {
    let merged = InboxMerge.merge([
      HostInboxSource(
        host: Self.laptop, sessions: [Self.session("a", repo: "/dev/app", cwd: "/dev/app/src")],
        catalog: Self.catalog([Self.repo("/dev/app", "webshop")])
      ),
      HostInboxSource(
        host: Self.mini, sessions: [Self.session("b", repo: "/dev/app")],
        catalog: Self.catalog([Self.repo("/dev/app", "backend")])
      ),
    ])
    let groups = folders(merged)
    #expect(Set(groups.map(\.title)) == ["webshop", "backend"])
    #expect(groups.first { $0.title == "webshop" }?.sessions.map(\.id) == ["mbp/a"])
    #expect(groups.first { $0.title == "backend" }?.sessions.map(\.id) == ["mini/b"])
    #expect(groups.first { $0.title == "webshop" }?.sections.first?.isMain == true, "worktrees still match")
    #expect(merged.origin(of: "mbp/a")?.session.cwd == "/dev/app/src", "rows keep the real path")
  }

  @Test func theSameNameAtDifferentPathsSaysWhichMachine() {
    let merged = InboxMerge.merge([
      HostInboxSource(host: Self.laptop, sessions: [Self.session("a", repo: "/Users/j/api")], catalog: nil),
      HostInboxSource(host: Self.mini, sessions: [Self.session("b", repo: "/srv/api")], catalog: nil),
    ])
    #expect(Set(folders(merged).map(\.title)) == ["api · MacBook Pro", "api · Mac mini"])

    let alone = InboxMerge.merge([
      HostInboxSource(host: Self.laptop, sessions: [Self.session("a", repo: "/Users/j/api")], catalog: nil),
    ])
    #expect(folders(alone).map(\.title) == ["api"], "one machine needs no suffix")
  }

  @Test func idleReposFromEveryMachineStayEntryPoints() {
    let merged = InboxMerge.merge([
      HostInboxSource(host: Self.laptop, sessions: [], catalog: Self.catalog([Self.repo("/dev/infra", "infra")])),
      HostInboxSource(host: Self.mini, sessions: [], catalog: Self.catalog([Self.repo("/dev/lab", "lab")])),
    ])
    let idle = InboxLayout.make(
      sessions: merged.sessions, catalog: merged.catalog, preferences: InboxPreferences(mode: .folder), now: Self.now
    ).first { $0.kind == .idleRepos }
    #expect(Set(idle?.idleEntries.map(\.repo.name) ?? []) == ["infra", "lab"])
  }

  // MARK: - By machine

  @Test func theMachineViewListsEveryMachineWithItsMultiplexerSessions() {
    let merged = InboxMerge.merge([
      HostInboxSource(host: Self.laptop, sessions: [
        Self.session("zmx:shop", .working, repo: nil),
        Self.session("tmux:default:%1", repo: nil, source: "tmux"),
        Self.session("tmux:default:%2", .needsYou(reason: .permission), repo: nil, source: "tmux"),
        Self.session("tmux:work:%7", repo: nil, source: "tmux"),
      ], catalog: nil),
      HostInboxSource(host: Self.mini, sessions: [], catalog: nil),
    ])
    let groups = InboxLayout.make(
      sessions: merged.sessions, catalog: nil, preferences: InboxPreferences(mode: .machine), now: Self.now,
      hosts: merged.hosts
    )
    #expect(groups.map(\.title) == ["MacBook Pro", "Mac mini"])
    #expect(groups.map(\.kind) == [.machine, .machine])
    #expect(groups.map(\.id) == ["machine:mbp", "machine:mini"])
    let titles = groups[0].sections.map { $0.title ?? "" }
    #expect(Set(titles) == ["zmx", "tmux · default", "tmux · work"])
    let tmux = groups[0].sections.first { $0.title == "tmux · default" }
    #expect(tmux?.sessions.count == 2)
    #expect(groups[1].sessions.isEmpty && groups[1].counts == "No agents", "a machine without agents still shows")
  }

  @Test func multiplexerSessionsComeFromTheSessionID() {
    func mux(_ id: String, _ source: String) -> String {
      var session = Fixtures.session(id, .idle)
      session.source = source
      return MultiplexerSession.of(session).title
    }
    #expect(mux("h/zmx:supa-1", "zmx") == "zmx")
    #expect(mux("h/herdr:pane-2", "herdr") == "herdr")
    #expect(mux("h/tmux:default:%3", "tmux") == "tmux · default")
    #expect(mux("h/zellij:work:terminal_1", "zellij") == "zellij · work")
    #expect(mux("demo-auth", "zmx") == "zmx")
  }
}
