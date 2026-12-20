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

  func layout(
    _ mode: InboxMode, _ sessions: [SessionSummary], activeOnly: Bool = true, pinned: Set<String> = [],
    favourites: Set<String> = []
  ) -> [InboxGroup] {
    InboxLayout.make(
      sessions: sessions, catalog: InboxLayoutTests.catalog,
      preferences: InboxPreferences(mode: mode, pinned: pinned, favourites: favourites, activeOnly: activeOnly),
      now: Self.now, calendar: InboxLayoutTests.calendar
    )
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

  @Test func offShowsEverySessionAsBefore() {
    let sessions = InboxLayoutTests.sessions
    for mode in InboxMode.allCases {
      let off = layout(mode, sessions, activeOnly: false)
      let before = InboxLayout.make(
        sessions: sessions, catalog: InboxLayoutTests.catalog, preferences: InboxPreferences(mode: mode),
        now: Self.now, calendar: InboxLayoutTests.calendar
      )
      #expect(off == before, "\(mode)")
    }
  }

  @Test func onKeepsOnlyActiveSessionsInEveryGrouping() {
    let sessions = InboxLayoutTests.sessions + [Self.session("helpers", .done, subagents: 3)]
    for mode in InboxMode.allCases {
      let groups = layout(mode, sessions)
      #expect(Set(groups.flatMap(\.sessions).map(\.id)) == ["ask", "work", "helpers"], "\(mode)")
      #expect(!groups.contains { $0.sessions.isEmpty }, "no empty groups or idle entry points in \(mode)")
    }
  }

  @Test func onKeepsTheGroupingOrder() {
    #expect(layout(.status, InboxLayoutTests.sessions).map(\.title) == ["Needs you", "Working"])
    let folders = layout(.folder, InboxLayoutTests.sessions)
    #expect(folders.map(\.title) == ["api", "shop"])
    #expect(folders[1].sections.map(\.title) == ["feat/auth"], "worktree sections without active rows drop out")
  }

  @Test func onHidesIdleReposAndFavouritesWithoutActiveSessions() {
    let groups = layout(.folder, InboxLayoutTests.sessions, favourites: ["/dev/alpha", InboxLayoutTests.shop])
    #expect(groups.map(\.title) == ["shop", "api"], "the favourite shop stays first; idle alpha drops out")
    #expect(!groups.contains { [.idleRepos, .otherFolders].contains($0.kind) })
  }

  @Test func pinnedSessionsStayPinnedOnlyWhileActive() {
    let groups = layout(.status, InboxLayoutTests.sessions, pinned: ["work", "idle"])
    #expect(groups.first?.kind == .pinned)
    #expect(groups.first?.sessions.map(\.id) == ["work"])
    #expect(!groups.flatMap(\.sessions).map(\.id).contains("idle"))
  }

  @Test func parkedActiveSessionsStayInTheCollapsedParkedGroup() {
    let sessions = [
      Self.session("live", .working),
      Self.session("parkedWorking", .working, parkedUntil: .some(nil)),
      Self.session("parkedIdle", .idle, parkedUntil: .some(nil)),
      Self.session("snoozedIdle", .done, parkedUntil: .some(Self.now.addingTimeInterval(3600))),
    ]
    for mode in InboxMode.allCases {
      let groups = layout(mode, sessions)
      #expect(groups.last?.kind == .parked, "\(mode)")
      #expect(groups.last?.collapsedByDefault == true)
      #expect(groups.last?.sessions.map(\.id) == ["parkedWorking"], "\(mode)")
      #expect(groups.dropLast().flatMap(\.sessions).map(\.id) == ["live"], "\(mode)")
    }
    let quiet = layout(.status, [Self.session("live", .working), Self.session("p", .idle, parkedUntil: .some(nil))])
    #expect(!quiet.contains { $0.kind == .parked }, "no Parked group when nothing parked is active")
  }

  @Test func searchNarrowsTheActiveSessionsFurther() {
    let host = InboxHost(id: "demo", name: "Demo")
    let inbox = InboxMerge.merge([
      HostInboxSource(host: host, sessions: InboxLayoutTests.sessions, catalog: InboxLayoutTests.catalog),
    ])
    let groups = InboxLayout.make(
      sessions: inbox.sessions, catalog: inbox.catalog,
      preferences: InboxPreferences(mode: .status, activeOnly: true), now: Self.now
    )
    func ids(_ query: String) -> [String] {
      inbox.matchingGroups(groups, query: query).flatMap(\.sessions).map(\.id)
    }
    #expect(ids("") == ["demo/ask", "demo/work"])
    #expect(ids("middleware") == ["demo/work"])
    #expect(ids("Billing").isEmpty, "an idle match stays hidden while the filter is on")
  }

  @Test func preferencesDifferWhenOnlyTheFilterDiffers() {
    // The scroll-frozen order (`InboxScrollOrder`) rebuilds when the preferences change.
    #expect(InboxPreferences(activeOnly: true) != InboxPreferences())
    #expect(InboxPreferences().activeOnly == false, "off by default")
  }
}
