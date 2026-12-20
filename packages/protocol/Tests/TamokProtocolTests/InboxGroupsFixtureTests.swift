import Foundation
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct InboxGroupsFixtureTests {
  @Test func groupFramesMatchFixturesAndRoundTrip() throws {
    let research = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
    let home = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000002"))
    let group = InboxGroupDefinition(id: research, name: "Research", tint: .slate)
    var hello = Hello(deviceId: "phone", lastSeq: nil)
    hello.groupsVersion = InboxGroups.wireVersion
    let requests: [ClientFrame] = [
      .hello(hello), .listGroups(requestId: "1"), .createGroup(requestId: "2", group: group),
      .renameGroup(requestId: "3", groupId: research, name: "Personal"),
      .setGroupTint(requestId: "4", groupId: research, tint: nil),
      .reorderGroups(requestId: "5", groupIds: [home, research]),
      .moveGroupMember(requestId: "6", member: .folder(repoId: "/repo"), groupId: research),
      .moveGroupMember(requestId: "7", member: .pinnedSession(sessionId: "fixture:one"), groupId: home),
      .moveGroupMember(requestId: "8", member: .folder(repoId: "/repo"), groupId: nil),
      .deleteGroup(requestId: "9", groupId: research),
      .reorderGroupsIfCurrent(requestId: "10", previous: [home, research], groupIds: [research, home]),
    ]
    let state = InboxGroups(
      groups: [InboxGroupDefinition(id: home, name: "Home"), group], folders: ["/repo": research],
      pinnedSessions: ["fixture:one": home]
    )
    let snapshots: [ServerFrame] = [.groups(InboxGroups()), .groups(state)]
    try check(requests, file: "client-groups.v1.json")
    try check(snapshots, file: "server-groups.v1.json")
    #expect(snapshots.allSatisfy { $0.seq == nil })

    var session = SessionSummary(
      id: "fixture:one", title: "One", agent: "agent", source: "fixture", cwd: "/repo/subdir",
      state: .idle, statusSource: .hook, updatedAt: .distantPast, repoRoot: "/repo"
    )
    #expect(state.groupID(for: session, isPinned: true) == home)
    #expect(state.groupID(for: session, isPinned: false) == research)
    session.id = "fixture:new"
    #expect(state.groupID(for: session, isPinned: true) == research)
    session.repoRoot = nil
    #expect(state.groupID(for: session, isPinned: false) == nil)
    session.cwd = "/repo"
    #expect(state.groupID(for: session, isPinned: false) == research)
  }

  private func check<T: Codable & Equatable>(_ frames: T, file: String) throws {
    let data = try Data(contentsOf: GoldenFixtureTests.fixtures.appending(path: file))
    #expect(try WireCoding.decoder().decode(T.self, from: data) == frames)
    let encoded = try WireCoding.wireEncoder().encode(frames)
    // Compare the JSON too: a decoder might ignore an unexpected field.
    let fixtureJSON = try #require(JSONSerialization.jsonObject(with: data) as? NSArray)
    #expect(try fixtureJSON.isEqual(JSONSerialization.jsonObject(with: encoded)))
  }
}
