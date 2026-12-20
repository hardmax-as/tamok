import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct SessionHierarchyTests {
  private func makeSession(
    id: String,
    title: String,
    parent: String? = nil,
    updatedAt: TimeInterval = 100
  ) -> SessionSummary {
    SessionSummary(
      id: id,
      title: title,
      agent: "claude",
      source: "zmx",
      cwd: "/repo/tamok",
      state: .working,
      statusSource: .hook,
      updatedAt: Date(timeIntervalSince1970: updatedAt),
      parentSessionId: parent
    )
  }

  @Test func sessionRowResolvedDepthIsZeroWhenUnlinkedOrOrphaned() {
    let plain = makeSession(id: "zmx:a", title: "Plain")
    let orphan = makeSession(id: "zmx:b", title: "Orphan", parent: "zmx:missing")
    #expect(SessionRow.resolvedDepth(for: plain, visibleSessionIDs: ["zmx:a", "zmx:b"]) == 0)
    #expect(SessionRow.resolvedDepth(for: orphan, visibleSessionIDs: ["zmx:a", "zmx:b"]) == 0)
    #expect(SessionRow.resolvedDepth(for: orphan, visibleSessionIDs: nil) == 0)
  }

  @Test func sessionRowResolvedDepthIsOneWhenLiveParentPresent() {
    let child = makeSession(id: "zmx:worker", title: "Worker", parent: "zmx:lead")
    #expect(SessionRow.resolvedDepth(for: child, visibleSessionIDs: ["zmx:lead", "zmx:worker"]) == 1)
    #expect(SessionRow.resolvedDepth(for: child, explicitDepth: 2, visibleSessionIDs: nil) == 2)
    #expect(SessionRow.resolvedDepth(for: child, explicitDepth: 9, visibleSessionIDs: nil) == 2)

    // Live iOS inbox rows carry a host-prefixed `HostSessionKey` while `HostStore.sessions.keys` stores raw IDs.
    let mergedChild = makeSession(id: "h1/zmx:worker", title: "Worker", parent: "zmx:lead")
    #expect(SessionRow.resolvedDepth(for: mergedChild, visibleSessionIDs: ["zmx:lead", "zmx:worker"]) == 1)
    #expect(SessionRow.resolvedDepth(for: mergedChild, visibleSessionIDs: ["h1/zmx:lead", "h1/zmx:worker"]) == 1)
    #expect(SessionRow.resolvedDepth(for: mergedChild, visibleSessionIDs: ["zmx:worker"]) == 0)

    let mergedSelf = makeSession(id: "h1/zmx:lead", title: "Lead", parent: "zmx:lead")
    #expect(SessionRow.resolvedDepth(for: mergedSelf, visibleSessionIDs: ["zmx:lead"]) == 0)
  }

  @Test func hostedFolderSectionOrdersWorkersBelowLead() {
    let lead = makeSession(id: "zmx:lead", title: "Lead", updatedAt: 10)
    let worker = makeSession(id: "zmx:worker", title: "Worker", parent: "zmx:lead", updatedAt: 50)
    let merged = InboxMerge.merge([
      HostInboxSource(host: InboxHost(id: "h1", name: "Mac"), sessions: [worker, lead], catalog: nil),
    ])
    let rawGroups = InboxLayout.make(
      sessions: merged.sessions, catalog: merged.catalog,
      preferences: .init(mode: .folder, sort: .lastActive), now: Date(timeIntervalSince1970: 100)
    )
    let ordered = HostedFolderSection.orderedGroups(rawGroups)
    let ids = ordered.flatMap(\.sessions).map(\.id)
    #expect(ids == ["h1/zmx:lead", "h1/zmx:worker"])
  }
}
