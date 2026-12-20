import Foundation
import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
nonisolated struct SubagentListTests {
  static let now = Date(timeIntervalSince1970: 1_795_900_000)

  @Test func runningThenFailuresComeBeforeFinishedWork() {
    let list = SubagentList([
      agent("done", .done, age: 10), agent("failed", .failed, age: 900),
      agent("running", .running, age: 3600), agent("unknown", .unknown, age: 1),
    ], now: Self.now)
    #expect(list.visible.map(\.id) == ["running", "failed", "unknown", "done"])
  }

  @Test func successfulRunsMoveToHistoryBeforeRecentFailures() {
    let list = SubagentList([
      agent("old-done", .done, age: 1801), agent("boundary", .done, age: 1800),
      agent("failed", .failed, age: 3600), agent("running", .running, age: 21600),
      agent("stopped", .stopped, age: 21600), agent("unknown", .unknown, age: 21600),
    ], now: Self.now)
    #expect(list.olderFinished.map(\.id) == ["old-done"])
    #expect(list.visible.map(\.id) == ["running", "failed", "boundary", "stopped", "unknown"])
  }

  @Test func missingOrFutureActivityNeverHidesFinishedWork() {
    var missing = agent("missing", .done, age: 21600)
    missing.lastActivityAt = nil
    missing.startedAt = Self.now.addingTimeInterval(-86400)
    let list = SubagentList([missing, agent("future", .done, age: -30)], now: Self.now)
    #expect(list.olderFinished.isEmpty)
    #expect(Set(list.visible.map(\.id)) == ["missing", "future"])
  }

  @Test func olderFinishedWorkIsAvailableInStableNewestFirstOrder() {
    let list = SubagentList([
      agent("b", .done, age: 7200), agent("a", .done, age: 7200), agent("newer", .done, age: 3600),
    ], now: Self.now)
    #expect(list.visible.isEmpty)
    #expect(list.olderFinished.map(\.id) == ["newer", "a", "b"])
    #expect(list.all.map(\.id) == ["newer", "a", "b"])
  }

  @Test func quietHistoryUsesOneLineUntilEveryCompletionIsOlderThanTwoHours() {
    #expect(SubagentList([agent("done", .done, age: 3600)], now: Self.now).header == .quiet)
    #expect(SubagentList([agent("done", .done, age: 7200)], now: Self.now).header == .quiet)
    #expect(SubagentList([agent("done", .done, age: 7201)], now: Self.now).header == .hidden)
    #expect(SubagentList([], now: Self.now).header == .hidden)
  }

  @Test func runningRecentFailuresAndUnknownAgesNeverDisappear() {
    #expect(SubagentList([agent("running", .running, age: 21600)], now: Self.now).header == .active)
    #expect(SubagentList([agent("failed", .failed, age: 60)], now: Self.now).header == .active)
    #expect(SubagentList([agent("unknown", .unknown, age: 21600)], now: Self.now).header != .hidden)
    let missing = SubagentSummary(id: "missing", title: "Missing", status: .done)
    #expect(SubagentList([missing], now: Self.now).header != .hidden)
    #expect(SubagentList([agent("future", .done, age: -30)], now: Self.now).header != .hidden)
  }

  @Test func failuresRemainVisibleForTwoHoursThenJoinFinishedHistory() {
    let recent = SubagentList([agent("failed", .failed, age: 7200)], now: Self.now)
    #expect(recent.header == .active)
    #expect(recent.visible.map(\.id) == ["failed"])
    #expect(recent.olderFinished.isEmpty)

    let old = SubagentList([agent("failed", .failed, age: 7201)], now: Self.now)
    #expect(old.header == .hidden)
    #expect(old.visible.isEmpty)
    #expect(old.olderFinished.map(\.id) == ["failed"])
    #expect(old.all.map(\.id) == ["failed"], "the menu retains failed history")

    let mixed = SubagentList([
      agent("failed", .failed, age: 7201), agent("done", .done, age: 60),
    ], now: Self.now)
    #expect(mixed.header == .quiet)
    #expect(mixed.visible.map(\.id) == ["done"])
  }

  @Test func failedRunsWithoutAKnownPastTimestampRemainActive() {
    let missing = SubagentSummary(id: "missing", title: "Missing", status: .failed)
    for subagent in [missing, agent("future", .failed, age: -30)] {
      let list = SubagentList([subagent], now: Self.now)
      #expect(list.header == .active)
      #expect(list.visible.count == 1)
      #expect(list.olderFinished.isEmpty)
    }
  }

  private func agent(_ id: String, _ status: SubagentSummary.Status, age: TimeInterval) -> SubagentSummary {
    SubagentSummary(id: id, title: id, status: status, lastActivityAt: Self.now.addingTimeInterval(-age))
  }
}
