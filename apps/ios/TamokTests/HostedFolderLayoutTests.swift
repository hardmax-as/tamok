import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct HostedFolderLayoutTests {
  @Test func assignmentsStayOnTheirHostAndOnlyLocalPinsOverrideTheFolder() {
    let projects = InboxGroupDefinition(id: UUID(), name: "Projects")
    let review = InboxGroupDefinition(id: UUID(), name: "Review")
    let now = Date(timeIntervalSince1970: 20)
    let row = SessionSummary(
      id: "one",
      title: "Review",
      agent: "codex",
      source: "terminal",
      cwd: "/shared",
      state: .working,
      statusSource: .hook,
      updatedAt: now
    )
    var second = row
    second.id = "two"
    let a = makeHost("a", rows: [row, second])
    let b = makeHost("b", rows: [row])
    a.store.apply(.groups(InboxGroups(
      groups: [review, projects],
      folders: ["/shared": projects.id],
      pinnedSessions: ["one": review.id, "two": review.id]
    )))
    let sections = HostedFolderSection.make(
      hosts: [a, b], preferences: InboxPreferences(mode: .folder, pinned: ["a/one"]), now: now, query: ""
    )
    #expect(sections.map(\.definition?.name) == ["Review", "Projects", nil, nil])
    #expect(sections.map { $0.folders.flatMap(\.sessions).map(\.id) } == [["a/one"], ["a/two"], [], ["b/one"]])
    #expect(Set(sections.map(\.id)).count == 4)
  }

  @Test func activeFilterHidesHostGroupsWithoutActiveSessionsLikeASearch() {
    let projects = InboxGroupDefinition(id: UUID(), name: "Projects")
    let quiet = InboxGroupDefinition(id: UUID(), name: "Quiet")
    let now = Date(timeIntervalSince1970: 20)
    func row(_ id: String, _ cwd: String, _ state: SessionState) -> SessionSummary {
      SessionSummary(
        id: id, title: id, agent: "codex", source: "terminal", cwd: cwd, state: state, statusSource: .hook,
        updatedAt: now
      )
    }
    let host = makeHost("a", rows: [row("busy", "/p", .working), row("rest", "/q", .idle), row("loose", "/r", .done)])
    host.store.apply(.groups(InboxGroups(groups: [projects, quiet], folders: ["/p": projects.id, "/q": quiet.id])))
    func names(activeOnly: Bool) -> [String?] {
      HostedFolderSection.make(
        hosts: [host], preferences: InboxPreferences(mode: .folder), now: now, query: "", activeOnly: activeOnly
      ).map(\.definition?.name)
    }
    #expect(names(activeOnly: false) == ["Projects", "Quiet", nil])
    #expect(names(activeOnly: true) == ["Projects"], "empty groups and the empty ungrouped section drop out")
  }

  @Test func anotherHostsFirstGroupPreservesTheLocalFolderAndPinOrder() throws {
    let fixture = InboxReorderFixture()
    let rows = fixture.inbox.sessions.compactMap { fixture.inbox.origin(of: $0.id)?.session }
    let local = makeHost("one", rows: rows)
    let other = makeHost("two", rows: [])
    other.store.apply(.groups(InboxGroups(groups: [.init(id: UUID(), name: "Review")])))
    let sections = try HostedFolderSection.make(
      hosts: [local, other],
      preferences: InboxPreferences(mode: .folder, sort: .nameAZ, pinned: ["one/Alpha", "one/Bravo"]),
      now: fixture.now, query: "", order: fixture.reordered()
    )
    let section = try #require(sections.first { $0.host.id == "one" })
    let moves = try #require(section.localOrder)
    #expect(section.folders.compactMap { $0.repo?.id } == ["/one/Web", "/one/API"])
    let pins = try #require(section.folders.first { $0.kind == .pinned }).sessions
    #expect(pins.map(\.title) == ["Bravo", "Alpha"])
    let firstPin = try #require(moves.pin("one/Bravo"))
    #expect(moves.peers(of: firstPin).map(\.id) == ["Bravo", "Alpha"])
  }

  @Test func dropIsScopedToTheHostAndTheActiveEditingSession() {
    let host = makeHost("a", rows: [])
    let first = InboxGroupDefinition(id: UUID(), name: "One")
    let last = InboxGroupDefinition(id: UUID(), name: "Two")
    host.store.setConnection(.live, liveID: UUID())
    host.store.apply(.groups(InboxGroups(groups: [first, last])))
    let editor = UUID()
    var orders: [[UUID]] = []
    let actions = FolderGroupActions(host: host, editor: editor) {
      if case let .reorder(ids, previous) = $0 {
        #expect(previous == [first.id, last.id])
        orders.append(ids)
      }
    }
    for (origin, token) in [("b", editor), ("a", UUID())] {
      #expect(!actions.drop(FolderGroupDrag(host: origin, source: .group(last.id), editor: token), on: first.id))
    }
    #expect(actions.drop(FolderGroupDrag(host: "a", source: .group(last.id), editor: editor), on: first.id))
    #expect(orders == [[last.id, first.id]])
  }

  private func makeHost(_ id: String, rows: [SessionSummary]) -> HostLink {
    let store = HostStore()
    store.apply(.snapshot(seq: 1, sessions: rows))
    let demo = DemoHost()
    return HostLink(
      id: id,
      record: nil,
      demoProfile: nil,
      store: store,
      connection: HostConnection(store: store, deviceId: id) { DemoTransport(host: demo) }
    )
  }
}
