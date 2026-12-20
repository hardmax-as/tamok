import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// Subagents in the app (TAM-47): the row badge and section texts, and the read-only transcript model.
@Suite(.timeLimit(.minutes(5)))
struct SubagentTests {
  static let now = Date(timeIntervalSince1970: 1_800_000_000)

  static let list: [SubagentSummary] = [
    SubagentSummary(id: "a1", title: "Tests", status: .running, activityLine: "$ swift test", startedAt: now),
    SubagentSummary(id: "a2", title: "Callers", status: .running),
    SubagentSummary(id: "a3", title: "Bench", status: .failed),
    SubagentSummary(id: "a4", title: "Docs", status: .done),
  ]

  @Test func badgeAndSummaryTexts() {
    #expect(SubagentStyle.badge(running: 2) == "2 running")
    #expect(SubagentStyle.badgeAccessibility(running: 1) == "1 subagent running")
    #expect(SubagentStyle.badgeAccessibility(running: 3) == "3 subagents running")
    #expect(SubagentStyle.summary(Self.list) == "4 subagents · 2 running · 1 failed · 1 done")
    #expect(SubagentStyle.summary([Self.list[3]]) == "1 subagent · 1 done")
    #expect(SubagentStyle.summary([]) == "No subagents")
  }

  @Test func everyStatusHasADistinctLabelAndSymbol() {
    let all: [SubagentSummary.Status] = [.running, .done, .failed, .stopped, .unknown]
    #expect(Set(all.map(SubagentStyle.label)).count == all.count)
    #expect(Set(all.map(SubagentStyle.symbol)).count == all.count)
  }

  /// The second line of a row: the live activity while running, else status and age.
  @Test func rowDetailShowsActivityWhileRunningElseStatusAndAge() {
    #expect(SubagentStyle.detail(Self.list[0], now: Self.now) == "$ swift test")
    var done = Self.list[3]
    done.lastActivityAt = Self.now.addingTimeInterval(-180)
    #expect(SubagentStyle.detail(done, now: Self.now) == "Done · 3m")
    #expect(SubagentStyle.detail(Self.list[2], now: Self.now) == "Failed")
  }

  struct Harness {
    let model: SubagentTranscriptModel
    let store: HostStore
    let client: FakeHostClient
  }

  func make(status: SubagentSummary.Status = .running, live: Bool = true) -> Harness {
    let store = HostStore()
    var session = SessionSummary(
      id: "s1", title: "Parent", agent: "claude", source: "zmx", cwd: nil, state: .working, statusSource: .hook,
      updatedAt: Self.now, capabilities: [.readTranscript]
    )
    session.subagents = [SubagentSummary(id: "a1", title: "Tests", agentType: "Explore", status: status)]
    store.apply(.snapshot(seq: 1, sessions: [session]))
    store.setConnection(live ? .live : .reconnecting(since: Self.now, attempt: 1))
    let client = FakeHostClient()
    let model = SubagentTranscriptModel(sessionId: "s1", subagentId: "a1", store: store, client: client)
    return Harness(model: model, store: store, client: client)
  }

  @Test func loadAsksTheHostAndReadsTheStore() async {
    let harness = make()
    let (model, store, client) = (harness.model, harness.store, harness.client)
    #expect(model.subagent?.title == "Tests")
    #expect(model.isLoading, "loading until the host answered")
    await model.load()
    #expect(client.calls == [.readSubagent("s1", "a1")])
    store.apply(.subagentTranscript(SubagentTranscript(
      sessionId: "s1", subagentId: "a1", entries: [TranscriptEntry(id: "e1", role: .user, text: "Write tests")]
    )))
    #expect(model.entries.map(\.text) == ["Write tests"])
    #expect(!model.isLoading)
    #expect(model.errorMessage == nil)
  }

  @Test func anOlderHostGetsAnUpdateHint() async {
    let harness = make()
    let (model, client) = (harness.model, harness.client)
    client.nextError = .server(WireError(code: .notSupported, message: "This host does not know that command."))
    await model.load()
    #expect(model.errorMessage == "This host can't show subagent transcripts yet. Update tamok-host on the Mac.")
    #expect(!model.isLoading)
  }

  @Test func aVanishedSubagentSaysSo() async {
    let harness = make()
    let (model, client) = (harness.model, harness.client)
    client.nextError = .server(WireError(code: .unknownSession, message: "No such subagent"))
    await model.load()
    #expect(model.errorMessage == "This subagent is no longer listed by the host.")
  }

  @Test func onlyARunningSubagentIsRefreshed() {
    #expect(make(status: .running).model.refreshes)
    #expect(!make(status: .done).model.refreshes)
    #expect(!make(status: .running, live: false).model.refreshes, "no refresh while the host is unreachable")
  }
}
