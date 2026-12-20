import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct InboxResourceTests {
  private let now = InboxLayoutTests.now
  private let english = Locale(identifier: "en_US_POSIX")

  private func usage(_ cpu: Double?, _ mb: UInt64, unreadable: Int = 0) -> SessionResourceUsage {
    SessionResourceUsage(cpuPercent: cpu, memoryBytes: mb << 20, processes: 2, unreadable: unreadable)
  }

  @Test func figuresIncludeUnitsAndDistinguishTheFirstSample() {
    #expect(ResourceText.spoken(usage(34.1, 512), locale: english) == "CPU 34 percent, memory 512 megabytes")
    #expect(ResourceText.spoken(usage(nil, 1024, unreadable: 1), locale: english)
      == "CPU unavailable, memory 1.0 gigabyte, partial reading")
    #expect(ResourceText.cpu(234.7) == "235%")
    #expect(ResourceText.memory(1536 << 20, locale: english) == "1.5 GB")
  }

  private func groups(_ inbox: MergedInbox, _ sort: InboxSort) -> [InboxGroup] {
    InboxLayout.make(
      sessions: inbox.sessions, catalog: inbox.catalog, preferences: InboxPreferences(sort: sort),
      now: now, hosts: inbox.hosts, resources: inbox.resources
    )
  }

  @Test func sortUsesEachHostsFiguresAndKeepsMissingBelowZero() {
    let rows = ["same", "tie", "first", "unknown"].map { InboxLayoutTests.session($0, ago: 0) }
    var a = HostInboxSource(host: InboxHost(id: "a", name: "A"), sessions: rows, catalog: nil)
    var b = HostInboxSource(host: InboxHost(id: "b", name: "B"), sessions: [rows[0]], catalog: nil)
    a.resources = [
      "same": usage(0, 400),
      "tie": usage(0, 400),
      "first": usage(nil, 1000),
      "unknown": usage(0, 0, unreadable: 2),
    ]
    b.resources = ["same": usage(190, 50)]
    let merged = InboxMerge.merge([a, b])
    let cpu = groups(merged, .mostCPU).flatMap(\.sessions).map(\.id)
    let memory = groups(merged, .mostMemory).flatMap(\.sessions).map(\.id)
    let keys = rows.map { HostSessionKey(hostId: "a", sessionId: $0.id).text }
    let other = HostSessionKey(hostId: "b", sessionId: "same").text
    #expect(cpu == [other, keys[0], keys[1], keys[2], keys[3]])
    #expect(memory == [keys[2], keys[0], keys[1], other, keys[3]])
    a.sessions.reverse()
    #expect(groups(InboxMerge.merge([b, a]), .mostCPU).flatMap(\.sessions).map(\.id) == cpu)
    b.resources.removeAll()
    #expect(groups(InboxMerge.merge([a, b]), .mostMemory).flatMap(\.sessions).last?.id == other)
  }

  @Test func newSampleReordersAfterTheDragEvenWhenAnotherSessionArrives() {
    let rows = ["one", "two"].map { InboxLayoutTests.session($0, ago: 0) }
    var source = HostInboxSource(host: InboxHost(id: "host", name: "Host"), sessions: rows, catalog: nil)
    source.resources = ["one": usage(90, 20), "two": usage(10, 80)]
    let old = InboxMerge.merge([source])
    let prefs = InboxPreferences(sort: .mostCPU)
    let frozen = InboxScrollOrder(groups: groups(old, .mostCPU), inbox: old, preferences: prefs, now: now)
    source.resources["two"] = usage(150, 80)
    source.sessions.append(InboxLayoutTests.session("new", ago: 0))
    source.resources["new"] = usage(50, 20)
    let new = InboxMerge.merge([source])
    let dragged = frozen.layout(inbox: new, preferences: prefs, now: now)
    #expect(dragged.flatMap(\.sessions).map(\.title) == ["one", "new", "two"])
    #expect(groups(new, .mostCPU).flatMap(\.sessions).map(\.title) == ["two", "one", "new"])
  }
}
