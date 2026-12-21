import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

/// The inbox's "Active" filter: which sessions count, the count on the control, and how the filter composes with
/// grouping, pinning, parking and search.
@Suite(.timeLimit(.minutes(5)))
struct InboxActiveFilterTests {
  static let now = InboxLayoutTests.now

  static func session(
    _ id: String, _ state: SessionState, repo: String? = InboxLayoutTests.shop, subagents: Int = 0,
    parkedUntil: Date?? = nil
  ) -> SessionSummary {
    var session = InboxLayoutTests.session(id, state, ago: 60, repo: repo)
    session.setActiveSubagents(subagents)
    if let parkedUntil {
      session.parking = SessionParking(since: now.addingTimeInterval(-600), until: parkedUntil)
    }
    return session
  }

  /// The layout of `sessions` on one host, narrowed by the Active filter as the inbox narrows it.
  func filtered(
    _ mode: InboxMode, _ sessions: [SessionSummary], pinned: Set<String> = [], favourites: Set<String> = [],
    query: String = ""
  ) -> [InboxGroup] {
    let inbox = InboxMerge.merge([
      HostInboxSource(host: InboxHost(id: "h", name: "Host"), sessions: sessions, catalog: InboxLayoutTests.catalog),
    ])
    let groups = InboxLayout.make(
      sessions: inbox.sessions, catalog: inbox.catalog,
      preferences: InboxPreferences(
        mode: mode, pinned: Set(pinned.map { "h/\($0)" }), favourites: favourites
      ),
      now: Self.now, calendar: InboxLayoutTests.calendar
    )
    return inbox.matchingGroups(groups, query: query, activeOnly: true)
  }

  func ids(_ groups: [InboxGroup]) -> [String] {
    groups.flatMap(\.sessions).map { String($0.id.dropFirst(2)) }
  }

  // MARK: - Which sessions count

  @Test func workingAndWaitingSessionsAreActive() {
    #expect(InboxActivity.isActive(Self.session("w", .working)))
    for reason in [SessionState.NeedsYouReason.permission, .question, .input] {
      #expect(InboxActivity.isActive(Self.session("n", .needsYou(reason: reason))), "\(reason)")
    }
  }

  @Test func idleDoneFailedAndUnknownSessionsAreNotActive() {
    for state in [SessionState.idle, .done, .failed, .unknown] {
      #expect(!InboxActivity.isActive(Self.session("x", state)), "\(state)")
    }
  }

  @Test func subagentsAtWorkKeepAStoppedSessionActiveLikeTheWorkspaceSidebar() {
    for state in [SessionState.idle, .done, .unknown] {
      #expect(InboxActivity.isActive(Self.session("x", state, subagents: 2)), "\(state)")
    }
    #expect(!InboxActivity.isActive(Self.session("f", .failed, subagents: 2)), "a failure is not hidden by subagents")
  }

  @Test func countIsTheNumberOfActiveSessionsParkedOnesIncluded() {
    let sessions = [
      Self.session("w", .working),
      Self.session("n", .needsYou(reason: .permission)),
      Self.session("i", .idle),
      Self.session("s", .done, subagents: 1),
      Self.session("p", .working, parkedUntil: .some(nil)),
      Self.session("f", .failed),
    ]
    #expect(InboxActivity.count(in: sessions) == 4)
    #expect(InboxActivity.count(in: []) == 0)
  }

  // MARK: - Composition

  @Test func onKeepsOnlyActiveSessionsInEveryGrouping() {
    let sessions = InboxLayoutTests.sessions + [Self.session("helpers", .done, subagents: 3)]
    for mode in InboxMode.allCases {
      let groups = filtered(mode, sessions)
      #expect(Set(ids(groups)) == ["ask", "work", "helpers"], "\(mode)")
      #expect(!groups.contains { $0.sessions.isEmpty }, "no empty groups or idle entry points in \(mode)")
    }
  }

  @Test func onKeepsTheGroupingOrder() {
    #expect(filtered(.status, InboxLayoutTests.sessions).map(\.title) == ["Needs you", "Working"])
    let folders = filtered(.folder, InboxLayoutTests.sessions)
    #expect(folders.map(\.title) == ["api", "shop"])
    #expect(folders[1].sections.map(\.title) == ["feat/auth"], "worktree sections without active rows drop out")
  }

  @Test func onHidesIdleReposAndFavouritesWithoutActiveSessions() {
    let groups = filtered(.folder, InboxLayoutTests.sessions, favourites: ["/dev/alpha", InboxLayoutTests.shop])
    #expect(groups.map(\.title) == ["shop", "api"], "the favourite shop stays first; idle alpha drops out")
    #expect(!groups.contains { [.idleRepos, .otherFolders].contains($0.kind) })
  }

  @Test func pinnedSessionsStayPinnedOnlyWhileActive() {
    let groups = filtered(.status, InboxLayoutTests.sessions, pinned: ["work", "idle"])
    #expect(groups.first?.kind == .pinned)
    #expect(ids(Array(groups.prefix(1))) == ["work"])
    #expect(!ids(groups).contains("idle"))
  }

  @Test func parkedActiveSessionsStayInTheCollapsedParkedGroup() {
    let sessions = [
      Self.session("live", .working),
      Self.session("parkedWorking", .working, parkedUntil: .some(nil)),
      Self.session("parkedIdle", .idle, parkedUntil: .some(nil)),
      Self.session("snoozedIdle", .done, parkedUntil: .some(Self.now.addingTimeInterval(3600))),
    ]
    for mode in InboxMode.allCases {
      let groups = filtered(mode, sessions)
      #expect(groups.last?.kind == .parked, "\(mode)")
      #expect(groups.last?.collapsedByDefault == true)
      #expect(ids(Array(groups.suffix(1))) == ["parkedWorking"], "\(mode)")
      #expect(ids(Array(groups.dropLast())) == ["live"], "\(mode)")
    }
    let quiet = filtered(.status, [Self.session("live", .working), Self.session("p", .idle, parkedUntil: .some(nil))])
    #expect(!quiet.contains { $0.kind == .parked }, "no Parked group when nothing parked is active")
  }

  @Test func searchNarrowsTheActiveSessionsFurther() {
    #expect(ids(filtered(.status, InboxLayoutTests.sessions, query: "middleware")) == ["work"])
    #expect(filtered(.status, InboxLayoutTests.sessions, query: "Billing").isEmpty, "an idle match stays hidden")
  }

  @Test func aDragKeepsTheActivityRowsHadWhenItBegan() {
    let inbox = InboxMerge.merge([
      HostInboxSource(host: InboxHost(id: "h", name: "Host"), sessions: [Self.session("w", .working)], catalog: nil),
    ])
    let preferences = InboxPreferences(mode: .status)
    let start = InboxLayout.make(sessions: inbox.sessions, catalog: nil, preferences: preferences, now: Self.now)
    let order = InboxScrollOrder(groups: start, inbox: inbox, preferences: preferences, now: Self.now)
    var stopped = inbox.sessions[0]
    stopped.state = .idle
    #expect(order.wasActive(stopped), "a row that stops mid-drag stays until the drag ends")
    #expect(!order.wasActive(Self.session("new", .idle)), "an arrival counts by its live state")
    let later = InboxMerge.merge([HostInboxSource(host: InboxHost(id: "h", name: "Host"), sessions: [
      Self.session("w", .idle),
    ], catalog: nil)])
    let groups = order.layout(inbox: later, preferences: preferences, now: Self.now)
    #expect(later.matchingGroups(groups, query: "", activeOnly: true, isActive: order.wasActive)
      .flatMap(\.sessions).map(\.id) == ["h/w"])
    #expect(later.matchingGroups(groups, query: "", activeOnly: true).isEmpty, "live activity drops it")
  }
}
