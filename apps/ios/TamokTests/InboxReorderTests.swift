import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

struct InboxReorderFixture {
  let now = Date(timeIntervalSince1970: 1000)
  let inbox: MergedInbox

  init(hosts: [String] = ["one"], working: Set<String> = []) {
    let sources = hosts.map { host in
      let rows = ["Alpha", "Bravo", "Charlie", "Delta", "Echo"].enumerated().map { index, name in
        SessionSummary(
          id: name, title: name, agent: "codex", source: "fixture",
          cwd: "/\(host)/\(index < 2 ? "Notes" : (index == 2 ? "API" : "Web"))",
          state: working.contains(name) ? .working : .idle, statusSource: .hook,
          updatedAt: Date(timeIntervalSince1970: Double(index))
        )
      }
      return HostInboxSource(host: InboxHost(id: host, name: host), sessions: rows, catalog: nil)
    }
    inbox = InboxMerge.merge(sources)
  }

  func layout(
    order: InboxManualOrder = .init(), sort: InboxSort = .nameAZ,
    pinTitles: Set<String> = ["Alpha", "Bravo"], query: String = "", activeOnly: Bool = false
  ) -> InboxReorderLayout {
    let pins = Set(inbox.sessions.filter { pinTitles.contains($0.title) }.map(\.id))
    let groups = InboxLayout.make(
      sessions: inbox.sessions, catalog: inbox.catalog,
      preferences: .init(mode: .folder, sort: sort, pinned: pins), now: now, hosts: inbox.hosts
    )
    return InboxReorderLayout(groups: groups, merged: inbox, order: order, query: query, activeOnly: activeOnly)
  }

  func reordered() throws -> InboxManualOrder {
    let layout = layout()
    var order = InboxManualOrder()
    let web = try #require(layout.groups.first { $0.repo?.id == "/one/Web" }.flatMap { layout.folder($0.id) })
    let api = try #require(layout.groups.first { $0.repo?.id == "/one/API" }.flatMap { layout.folder($0.id) })
    layout.move(web, to: api, in: &order)
    let pins = try #require(layout.groups.first { $0.kind == .pinned }).sessions.compactMap { layout.pin($0.id) }
    let alpha = try #require(pins.first { $0.scope.host == "one" && $0.id == "Alpha" })
    let bravo = try #require(pins.first { $0.scope.host == "one" && $0.id == "Bravo" })
    layout.move(bravo, to: alpha, in: &order)
    return order
  }
}

@Suite(.timeLimit(.minutes(5)))
struct InboxReorderTests {
  @Test func foldersAndPinsPersistPerHostWhileUnpinnedRowsFollowSort() throws {
    let fixture = InboxReorderFixture(hosts: ["one", "two"])
    let suite = "inbox-reorder-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    try defaults.set(fixture.reordered().data, forKey: InboxStorageKey.manualOrder)
    let store = try #require(UserDefaults(suiteName: suite))
    let order = try InboxManualOrder(data: #require(store.data(forKey: InboxStorageKey.manualOrder)))
    let byName = fixture.layout(order: order)
    let pins = try #require(byName.groups.first { $0.kind == .pinned }).sessions.compactMap { byName.pin($0.id) }
    #expect(pins.filter { $0.scope.host == "one" }.map(\.id) == ["Bravo", "Alpha"])
    #expect(pins.filter { $0.scope.host == "two" }.map(\.id) == ["Alpha", "Bravo"])
    let folders = byName.groups.compactMap { byName.folder($0.id) }
    #expect(folders.filter { $0.scope.host == "one" }.map(\.id) == ["/one/Web", "/one/API"])
    #expect(folders.filter { $0.scope.host == "two" }.map(\.id) == ["/two/API", "/two/Web"])
    let web = try #require(byName.groups.first { $0.repo?.id == "/one/Web" })
    #expect(web.sessions.map(\.title) == ["Delta", "Echo"])
    let byActivity = fixture.layout(order: order, sort: .lastActive)
    #expect(byActivity.groups.first { $0.id == web.id }?.sessions.map(\.title) == ["Echo", "Delta"])
  }

  @Test func movingInSearchKeepsTheUnfilteredOrderOfOtherPins() throws {
    let fixture = InboxReorderFixture()
    let titles = Set(fixture.inbox.sessions.map(\.title))
    let filtered = fixture.layout(pinTitles: titles, query: "/one/Web")
    let rows = try #require(filtered.groups.first).sessions.compactMap { filtered.pin($0.id) }
    let first = try #require(rows.first)
    let last = try #require(rows.last)
    #expect(filtered.peers(of: first).map(\.id) == ["Delta", "Echo"])
    var order = InboxManualOrder()
    filtered.move(last, to: first, in: &order)
    let restored = fixture.layout(order: order, pinTitles: titles)
    #expect(restored.groups.first?.sessions.map(\.title) == ["Alpha", "Bravo", "Charlie", "Echo", "Delta"])
  }

  @Test func movingUnderTheActiveFilterKeepsTheOrderOfHiddenPins() throws {
    let fixture = InboxReorderFixture(working: ["Charlie", "Echo"])
    let titles = Set(fixture.inbox.sessions.map(\.title))
    let filtered = fixture.layout(pinTitles: titles, activeOnly: true)
    let rows = try #require(filtered.groups.first).sessions.compactMap { filtered.pin($0.id) }
    #expect(rows.map(\.id) == ["Charlie", "Echo"])
    var order = InboxManualOrder()
    try filtered.move(#require(rows.last), to: #require(rows.first), in: &order)
    let restored = fixture.layout(order: order, pinTitles: titles)
    #expect(restored.groups.first?.sessions.map(\.title) == ["Alpha", "Bravo", "Echo", "Charlie", "Delta"])
  }

  @Test func retiredPinLosesItsRankWhileOtherPinsAndFoldersKeepTheirs() throws {
    let fixture = InboxReorderFixture(hosts: ["one", "two"])
    var order = try fixture.reordered()
    let kept = Set([HostSessionKey(hostId: "one", sessionId: "Alpha").text])
    let storedKept = StoredSet.encode(kept)
    let prunedData = try #require(InboxManualOrder.prunedPins(in: order.data, keeping: storedKept))
    #expect(InboxManualOrder.prunedPins(in: prunedData, keeping: storedKept) == nil)
    let removed = order.prunePins(keeping: kept)
    let removedAgain = order.prunePins(keeping: kept)
    #expect(removed)
    #expect(!removedAgain)
    let layout = fixture.layout(order: InboxManualOrder(data: prunedData))
    let pins = try #require(layout.groups.first { $0.kind == .pinned }).sessions.compactMap { layout.pin($0.id) }
    #expect(pins.filter { $0.scope.host == "one" }.map(\.id) == ["Alpha", "Bravo"])
    #expect(layout.groups.compactMap { layout.folder($0.id) }.filter { $0.scope.host == "one" }.map(\.id)
      == ["/one/Web", "/one/API"])
  }

  @Test func movesRetainAbsentPeersAndRejectAnotherHost() {
    let peers = ["a", "b", "c", "d"].map { InboxOrderItem(scope: .init(host: "one", kind: .pin), id: $0) }
    var order = InboxManualOrder()
    order.move(peers[3], to: peers[0], among: peers)
    order.move(peers[2], to: peers[0], among: [peers[0], peers[2]])
    order.move(.init(scope: .init(host: "two", kind: .pin), id: "b"), to: peers[0], among: peers)
    var shown = peers
    order.apply(&shown) { $0 }
    #expect(shown.map(\.id) == ["d", "c", "b", "a"])
  }
}
