import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct InboxSearchTests {
  let inbox: MergedInbox
  let groups: [InboxGroup]

  init() {
    let now = InboxLayoutTests.now
    let host = InboxHost(id: "demo", name: "Demo")
    var catalog = InboxLayoutTests.catalog
    catalog.repos[0].name = "Storefront"
    inbox = InboxMerge.merge([HostInboxSource(host: host, sessions: InboxLayoutTests.sessions, catalog: catalog)])
    groups = InboxLayout.make(
      sessions: inbox.sessions, catalog: inbox.catalog,
      preferences: InboxPreferences(mode: .folder, sort: .nameAZ, pinned: ["demo/idle"]), now: now
    )
  }

  @Test func matchesTitleRepositoryAndWorktreePath() {
    func ids(_ query: String) -> [String] {
      inbox.matchingGroups(groups, query: query).flatMap(\.sessions).map(\.id)
    }
    #expect(ids("  MIDDLEware ") == ["demo/work"])
    #expect(ids("Storefront") == ["demo/idle", "demo/work", "demo/old"])
    #expect(ids("/dev/shop") == ids("Storefront"))
    #expect(ids("/wt/shop/feat-") == ["demo/work"])
    #expect(ids("no folder at all") == ["demo/nowhere"])
    #expect(ids("/scratch") == ["demo/loose"])
    #expect(ids("zebra").isEmpty)
  }

  @Test func keepsScopeSectionsAndSortAndRestoresBlankSearch() {
    let scoped = groups.filter { $0.kind == .repo }
    let matches = inbox.matchingGroups(scoped, query: "storefront")
    #expect(matches.map(\.title) == ["Storefront"])
    #expect(matches.first?.sections.map(\.title) == ["feat/auth", "main"])
    #expect(matches.first?.sessions.map(\.id) == ["demo/work", "demo/old"])
    #expect(inbox.matchingGroups(groups, query: " \n") == groups)
    #expect(inbox.matchingGroups(scoped, query: "") == scoped)

    let sorted = InboxLayout.make(
      sessions: inbox.sessions, catalog: inbox.catalog, preferences: InboxPreferences(mode: .agent, sort: .nameAZ),
      now: InboxLayoutTests.now
    )
    #expect(inbox.matchingGroups(sorted, query: "storefront").flatMap(\.sessions).map(\.title)
      == ["Archive", "Auth middleware", "Billing"])
  }
}
