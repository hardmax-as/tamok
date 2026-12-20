import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct InboxScrollOrderTests {
  let now = InboxLayoutTests.now

  func fixture() -> [HostInboxSource] {
    (0 ..< 2).map { host in
      let rows = (0 ..< 40).map { index in
        let repo = "/repos/project-\(index % 8)"
        return InboxLayoutTests.session(
          "agent-\(index)", index.isMultiple(of: 3) ? .working : .idle,
          ago: Double(index + 1) * 60, repo: repo, title: "Task \(index)"
        )
      }
      return HostInboxSource(host: InboxHost(id: "host-\(host)", name: "Machine \(host)"), sessions: rows, catalog: nil)
    }
  }

  func update(_ sources: inout [HostInboxSource], step: Int) {
    let host = step % 2
    let index = step / 2 % 40
    sources[host].sessions[index].state = .needsYou(reason: .question)
    sources[host].sessions[index].inboxRow = InboxRow(
      lastActivityAt: now.addingTimeInterval(Double(step)), activityLine: "Update \(step)"
    )
  }

  func layout(_ inbox: MergedInbox, _ preferences: InboxPreferences) -> [InboxGroup] {
    InboxLayout.make(
      sessions: inbox.sessions, catalog: inbox.catalog, preferences: preferences, now: now, hosts: inbox.hosts
    )
  }

  @Test(arguments: [InboxMode.status, .folder, .machine, .agent, .recent])
  func liveChangesKeepTheirPositionUntilRest(mode: InboxMode) {
    var sources = fixture()
    let preferences = InboxPreferences(mode: mode)
    let initial = InboxMerge.merge(sources)
    let groups = layout(initial, preferences)
    let order = InboxScrollOrder(groups: groups, inbox: initial, preferences: preferences, now: now)
    let ids = groups.flatMap(\.sessions).map(\.id)
    #expect(Set(ids).count == 80)
    for step in 0 ..< 20 {
      update(&sources, step: step)
      let merged = InboxMerge.merge(sources)
      let duringDrag = order.layout(inbox: merged, preferences: preferences, now: now)
      #expect(duringDrag.flatMap(\.sessions).map(\.id) == ids)
      let key = HostSessionKey(hostId: sources[step % 2].host.id, sessionId: "agent-\(step / 2)").text
      let row = duringDrag.flatMap(\.sessions).first { $0.id == key }
      #expect(row?.inboxRow?.activityLine == "Update \(step)")
      #expect(row?.state == .needsYou(reason: .question))
    }
    let settled = layout(InboxMerge.merge(sources), preferences)
    #expect(settled.flatMap(\.sessions).map(\.id) != ids)
  }

  @Test func arrivalsRemovalsAndUserSortsStillReachTheList() {
    var sources = fixture()
    let initial = InboxMerge.merge(sources)
    let preferences = InboxPreferences()
    let order = InboxScrollOrder(
      groups: layout(initial, preferences),
      inbox: initial,
      preferences: preferences,
      now: now
    )
    let removed = sources[0].sessions.removeFirst()
    sources[1].sessions.append(InboxLayoutTests.session("new", .failed, ago: 0))
    let updated = InboxMerge.merge(sources)
    let rows = order.layout(inbox: updated, preferences: preferences, now: now).flatMap(\.sessions)
    #expect(rows.count == 80)
    #expect(rows.contains { $0.id == HostSessionKey(hostId: "host-1", sessionId: "new").text })
    #expect(!rows.contains { $0.id == HostSessionKey(hostId: "host-0", sessionId: removed.id).text })
    let chosen = InboxPreferences(mode: .agent, sort: .nameAZ)
    #expect(order.layout(inbox: updated, preferences: chosen, now: now) == layout(updated, chosen))
  }
}
