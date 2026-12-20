import Foundation
import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct SessionHierarchyTests {
  private func makeSession(
    id: String,
    title: String? = nil,
    parent: String? = nil,
    updatedAt: TimeInterval = 100
  ) -> SessionSummary {
    SessionSummary(
      id: id,
      title: title ?? id,
      agent: "codex",
      source: "zmx",
      cwd: "/repo/app",
      state: .working,
      statusSource: .hook,
      updatedAt: Date(timeIntervalSince1970: updatedAt),
      parentSessionId: parent
    )
  }

  @Test func unlinkedSessionsStayIdenticalWithDepthZero() {
    let sessions = [makeSession(id: "a"), makeSession(id: "b"), makeSession(id: "c")]
    let ordered = SessionHierarchy.order(sessions)
    #expect(ordered.map(\.id) == ["a", "b", "c"])
    #expect(ordered.allSatisfy { $0.depth == 0 })
  }

  @Test func nestsChildrenImmediatelyBelowLiveParentPreservingSiblingOrder() {
    let child2 = makeSession(id: "zmx:w2", parent: "zmx:lead")
    let lead = makeSession(id: "zmx:lead")
    let child1 = makeSession(id: "zmx:w1", parent: "zmx:lead")
    let other = makeSession(id: "zmx:other")
    let ordered = SessionHierarchy.order([child2, lead, child1, other])
    #expect(ordered.map(\.id) == ["zmx:lead", "zmx:w2", "zmx:w1", "zmx:other"])
    #expect(ordered.map(\.depth) == [0, 1, 1, 0])
  }

  @Test func orphanedChildrenFallBackToTopLevel() {
    let orphan = makeSession(id: "zmx:w1", parent: "zmx:gone")
    let other = makeSession(id: "zmx:other")
    let ordered = SessionHierarchy.order([orphan, other])
    #expect(ordered.map(\.id) == ["zmx:w1", "zmx:other"])
    #expect(ordered.map(\.depth) == [0, 0])
  }

  @Test func selfParentAndCyclesNeverLoopOrDropSessions() {
    let selfLinked = makeSession(id: "zmx:self", parent: "zmx:self")
    let a = makeSession(id: "zmx:a", parent: "zmx:b")
    let b = makeSession(id: "zmx:b", parent: "zmx:a")
    let c = makeSession(id: "zmx:c", parent: "zmx:d")
    let d = makeSession(id: "zmx:d", parent: "zmx:e")
    let e = makeSession(id: "zmx:e", parent: "zmx:c")
    let ordered = SessionHierarchy.order([selfLinked, a, b, c, d, e], maxDepth: 2)
    #expect(Set(ordered.map(\.id)) == Set(["zmx:self", "zmx:a", "zmx:b", "zmx:c", "zmx:d", "zmx:e"]))
    #expect(ordered.count == 6)
    #expect(ordered.first?.id == "zmx:self" && ordered.first?.depth == 0)
    #expect(ordered.allSatisfy { $0.depth <= 2 })
  }

  @Test func clampsDeepChainsToMaxDepth() {
    let root = makeSession(id: "r")
    let child = makeSession(id: "c", parent: "r")
    let grand = makeSession(id: "g", parent: "c")
    let depth1 = SessionHierarchy.order([grand, child, root], maxDepth: 1)
    #expect(depth1.map(\.id) == ["r", "c", "g"])
    #expect(depth1.map(\.depth) == [0, 1, 1])

    let depth2 = SessionHierarchy.order([grand, child, root], maxDepth: 2)
    #expect(depth2.map(\.id) == ["r", "c", "g"])
    #expect(depth2.map(\.depth) == [0, 1, 2])
  }

  @Test func hostScopedKeysOnlyNestUnderParentOnSameHost() {
    let leadA = makeSession(id: HostSessionKey(hostId: "mac-a", sessionId: "zmx:lead").text)
    let workerA = makeSession(id: HostSessionKey(hostId: "mac-a", sessionId: "zmx:w1").text, parent: "zmx:lead")
    let workerB = makeSession(id: HostSessionKey(hostId: "mac-b", sessionId: "zmx:w2").text, parent: "zmx:lead")
    let ordered = SessionHierarchy.order([workerB, workerA, leadA])
    #expect(ordered.map(\.id) == [workerB.id, leadA.id, workerA.id])
    #expect(ordered.map(\.depth) == [0, 0, 1])
  }

  @Test func groupedReordersSectionsWithoutChangingUnlinkedGroups() {
    let lead = makeSession(id: "mac/zmx:lead", updatedAt: 10)
    let worker = makeSession(id: "mac/zmx:worker", parent: "zmx:lead", updatedAt: 20)
    let groups = InboxLayout.make(
      sessions: [worker, lead], catalog: nil, preferences: .init(mode: .status, sort: .lastActive),
      now: Date(timeIntervalSince1970: 100)
    )
    #expect(groups.first?.sessions.map(\.id) == ["mac/zmx:worker", "mac/zmx:lead"])
    let nested = SessionHierarchy.grouped(groups)
    #expect(nested.first?.sessions.map(\.id) == ["mac/zmx:lead", "mac/zmx:worker"])
  }
}
