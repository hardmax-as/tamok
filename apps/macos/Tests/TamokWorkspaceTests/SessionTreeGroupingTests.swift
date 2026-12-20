import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

@Suite(.timeLimit(.minutes(5)))
struct SessionTreeGroupingTests {
  private func makeSession(
    id: String,
    parent: String? = nil,
    updatedAt: TimeInterval = 100
  ) -> SessionSummary {
    SessionSummary(
      id: id,
      title: id,
      agent: "codex",
      source: "zmx",
      cwd: "/repo/tamok",
      state: .working,
      statusSource: .hook,
      updatedAt: Date(timeIntervalSince1970: updatedAt),
      parentSessionId: parent
    )
  }

  @Test func ordersChildrenImmediatelyUnderParentAndComputesIndent() {
    let leadKey = HostSessionKey(hostId: "mac", sessionId: "zmx:lead").text
    let workerKey = HostSessionKey(hostId: "mac", sessionId: "zmx:w1").text
    let otherKey = HostSessionKey(hostId: "mac", sessionId: "zmx:other").text
    let entries = SessionTreeGrouping.order([
      makeSession(id: workerKey, parent: "zmx:lead"),
      makeSession(id: leadKey),
      makeSession(id: otherKey),
    ])
    #expect(entries.map(\.id) == [leadKey, workerKey, otherKey])
    #expect(entries.map(\.depth) == [0, 1, 0])
    #expect(SessionTreeGrouping.leadingIndent(for: 0) == 0)
    #expect(SessionTreeGrouping.leadingIndent(for: 1) == SessionTreeGrouping.indentPerLevel)
    #expect(SessionTreeGrouping.leadingIndent(for: 5) == SessionTreeGrouping.indentPerLevel * 2)
  }

  @Test func unlinkedAndOrphanSessionsKeepZeroIndentAndOriginalOrder() {
    let a = HostSessionKey(hostId: "mac", sessionId: "zmx:a").text
    let b = HostSessionKey(hostId: "mac", sessionId: "zmx:b").text
    let entries = SessionTreeGrouping.order([
      makeSession(id: a, parent: "zmx:dead"),
      makeSession(id: b),
    ])
    #expect(entries.map(\.id) == [a, b])
    #expect(entries.allSatisfy { $0.depth == 0 })
  }
}
