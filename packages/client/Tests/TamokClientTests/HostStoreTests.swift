import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct HostStoreTests {
  func session(_ id: String, _ state: SessionState, age: TimeInterval = 0) -> SessionSummary {
    SessionSummary(
      id: id, title: id, agent: "claude", source: "zmx", cwd: nil, state: state,
      statusSource: .hook, updatedAt: Date(timeIntervalSince1970: 1_000_000 - age)
    )
  }

  @Test func inboxPutsNeedsYouFirstThenFailedThenWorking() {
    let store = HostStore()
    store.apply(.snapshot(seq: 1, sessions: [
      session("idle", .idle), session("work", .working), session("fail", .failed),
      session("ask", .needsYou(reason: .question)),
    ]))
    #expect(store.inbox.map(\.id) == ["ask", "fail", "work", "idle"])
  }

  @Test func duplicateFramesFromReplayAreIgnored() {
    let store = HostStore()
    store.apply(.snapshot(seq: 5, sessions: [session("a", .working)]))
    store.apply(.sessionUpdated(seq: 6, session: session("a", .done)))
    store.apply(.sessionUpdated(seq: 6, session: session("a", .failed)))
    #expect(store.sessions["a"]?.state == .done)
    #expect(store.lastSeq == 6)
  }

  @Test func removalDropsTheSession() {
    let store = HostStore()
    store.apply(.snapshot(seq: 1, sessions: [session("a", .working)]))
    store.apply(.sessionRemoved(seq: 2, id: "a"))
    #expect(store.inbox.isEmpty)
  }
}
