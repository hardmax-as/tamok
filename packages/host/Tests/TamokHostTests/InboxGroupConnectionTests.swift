import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(1)))
struct InboxGroupConnectionTests {
  @Test func pairedDevicesGetTheSameLayoutOnConnectEditListAndReplay() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let phone = try await host.pairDevice()
    let mac = try await host.pairDevice(name: "Workspace")
    let writer = host.connect(token: phone.token)
    defer { writer.close() }
    let observer = host.connect(token: mac.token)
    defer { observer.close() }
    try await writer.negotiateGroups(phone.deviceId)
    let seq = try await writer.receive { $0.seq }
    try await observer.negotiateGroups(mac.deviceId)
    #expect(try await writer.receiveGroups() == InboxGroups())
    #expect(try await observer.receiveGroups() == InboxGroups())

    let group = InboxGroupDefinition(id: UUID(), name: "Private name", tint: .stone)
    let create = ClientFrame.createGroup(requestId: "create", group: group)
    let first = InboxGroups(groups: [group])
    try await writer.send(create)
    #expect(try await writer.receiveGroups() == first)
    #expect(try await observer.receiveGroups() == first)
    #expect(try await writer.groupReceipt("create") == nil)
    try await writer.send(create)
    #expect(try await writer.groupReceipt("create") == nil)

    let folder = "/private/example"
    let final = InboxGroups(groups: [group], folders: [folder: group.id])
    try await observer.send(.moveGroupMember(requestId: "move", member: .folder(repoId: folder), groupId: group.id))
    #expect(try await writer.receiveGroups() == final)
    #expect(try await observer.receiveGroups() == final)
    #expect(try await observer.groupReceipt("move") == nil)
    try await writer.send(.listGroups(requestId: "list"))
    #expect(try await writer.receiveGroups() == final)
    #expect(try await writer.groupReceipt("list") == nil)

    let reconnect = host.connect(token: phone.token)
    defer { reconnect.close() }
    try await reconnect.negotiateGroups(phone.deviceId, lastSeq: seq)
    #expect(try await reconnect.receiveGroups() == final)

    let entries = await host.runtime.audit.entries()
    #expect(entries.map(\.kind) == Array(repeating: .updateGroups, count: 4))
    #expect(entries.map(\.result) == [AuditEntry.requested, "ok", AuditEntry.requested, "ok"])
    #expect(entries.map(\.byteCount) == [group.name.utf8.count, group.name.utf8.count, 0, 0])
    let log = try String(contentsOf: host.runtime.audit.url, encoding: .utf8)
    #expect(!log.contains(group.name) && !log.contains(folder))
    #expect(await host.fixture.recordedWrites.isEmpty)
  }

  @Test func twoDevicesMovingDifferentGroupsFromOneSnapshotSeeAConflict() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let groups = ["A", "B", "C", "D"].map { InboxGroupDefinition(id: UUID(), name: $0) }
    try await host.runtime.server.groups.update { $0.groups = groups }
    let phone = try await host.pairDevice()
    let mac = try await host.pairDevice()
    let first = host.connect(token: phone.token)
    let second = host.connect(token: mac.token)
    defer { first.close(); second.close() }
    try await first.negotiateGroups(phone.deviceId)
    try await second.negotiateGroups(mac.deviceId)
    let original = try await first.receiveGroups().groups.map(\.id)
    #expect(try await second.receiveGroups().groups.map(\.id) == original)
    let firstMove = [original[1], original[0], original[2], original[3]]
    let secondMove = [original[0], original[1], original[3], original[2]]
    try await first.send(.reorderGroupsIfCurrent(requestId: "ab", previous: original, groupIds: firstMove))
    #expect(try await first.groupReceipt("ab") == nil)
    try await second.send(.reorderGroupsIfCurrent(requestId: "cd", previous: original, groupIds: secondMove))
    #expect(try await second.groupReceipt("cd")?.code == .refused)
    #expect(try await host.runtime.server.groups.snapshot().groups.map(\.id) == firstMove)
  }

  @Test func legacyReorderReturnsTheOrderAcceptedFromAnUpdatedClient() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let groups = ["A", "B", "C", "D"].map { InboxGroupDefinition(id: UUID(), name: $0) }
    try await host.runtime.server.groups.update { $0.groups = groups }
    let phone = try await host.pairDevice()
    let mac = try await host.pairDevice()
    let legacy = host.connect(token: phone.token)
    let updated = host.connect(token: mac.token)
    defer { legacy.close(); updated.close() }
    try await legacy.negotiateGroups(phone.deviceId)
    try await updated.negotiateGroups(mac.deviceId)
    let original = try await legacy.receiveGroups().groups.map(\.id)
    #expect(try await updated.receiveGroups().groups.map(\.id) == original)

    let accepted = [original[1], original[0], original[2], original[3]]
    try await updated.send(.reorderGroupsIfCurrent(requestId: "new", previous: original, groupIds: accepted))
    #expect(try await updated.groupReceipt("new") == nil)
    #expect(try await legacy.receiveGroups().groups.map(\.id) == accepted)

    let stale = [original[0], original[1], original[3], original[2]]
    try await legacy.send(.reorderGroups(requestId: "stale", groupIds: stale))
    #expect(try await legacy.receiveGroups().groups.map(\.id) == accepted)
    #expect(try await legacy.groupReceipt("stale")?.code == .refused)
    #expect(try await host.runtime.server.groups.snapshot().groups.map(\.id) == accepted)

    try await legacy.send(.reorderGroups(requestId: "same", groupIds: accepted))
    #expect(try await legacy.receiveGroups().groups.map(\.id) == accepted)
    #expect(try await legacy.groupReceipt("same") == nil)
  }

  @Test func groupEditsReturnReceiptsAndKeepRejectedNamesOutOfTheAudit() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.negotiateGroups(device.deviceId)
    _ = try await client.receiveGroups()

    var group = InboxGroupDefinition(id: UUID(), name: "First")
    try await client.send(.createGroup(requestId: "c", group: group))
    #expect(try await client.groupReceipt("c") == nil)

    group.name = "Personal"
    try await client.send(.renameGroup(requestId: "r", groupId: group.id, name: group.name))
    #expect(try await client.receiveGroups().groups == [group])
    #expect(try await client.groupReceipt("r") == nil)
    group.tint = .slate
    try await client.send(.setGroupTint(requestId: "t", groupId: group.id, tint: group.tint))
    #expect(try await client.receiveGroups().groups == [group])
    #expect(try await client.groupReceipt("t") == nil)

    let invalid = "private\nname"
    try await client.send(.renameGroup(requestId: "invalid", groupId: group.id, name: invalid))
    #expect(try await client.groupReceipt("invalid")?.code == .refused)
    try await client.send(.deleteGroup(requestId: "d", groupId: group.id))
    #expect(try await client.receiveGroups() == InboxGroups())
    #expect(try await client.groupReceipt("d") == nil)

    let audit = await host.runtime.audit.outcomes()
    #expect(audit.map(\.detail) == ["create", "rename", "tint", "rename", "delete"])
    #expect(audit.map(\.result) == ["ok", "ok", "ok", "refused", "ok"])
    #expect(audit.map(\.byteCount) == [5, group.name.utf8.count, 0, invalid.utf8.count, 0])
    let log = try String(contentsOf: host.runtime.audit.url, encoding: .utf8)
    #expect(!log.contains(group.name) && !log.contains("private"))
  }

  @Test(arguments: [nil, 2] as [Int?])
  func unknownOrOmittedGroupsVersionReceivesNoGroupFrames(version: Int?) async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    var hello = Hello(deviceId: device.deviceId, lastSeq: nil)
    hello.groupsVersion = version
    try await client.send(.hello(hello))
    let group = InboxGroupDefinition(id: UUID(), name: "First")
    try await client.send(.createGroup(requestId: "denied", group: group))
    let replies = try await client.receive { frames in frames.contains { $0.writeResult("denied") != nil } }
    #expect(!replies.contains { $0.inboxGroups != nil })
    guard case let .writeResult("denied", error) = replies.last else {
      Issue.record("Missing refusal for the unnegotiated group request")
      return
    }
    #expect(error?.code == .notSupported)

    let writer = host.connect(token: device.token)
    defer { writer.close() }
    try await writer.negotiateGroups(device.deviceId)
    #expect(try await writer.receiveGroups() == InboxGroups())
    try await writer.send(.createGroup(requestId: "accepted", group: group))
    #expect(try await writer.groupReceipt("accepted") == nil)

    try await client.send(.ping(nonce: 42))
    let pending = try await client.receive { $0.contains(.pong(nonce: 42)) }
    #expect(!pending.contains { $0.inboxGroups != nil })
  }
}

private extension WSClient {
  func negotiateGroups(_ device: String, lastSeq: UInt64? = nil) async throws {
    var hello = Hello(deviceId: device, lastSeq: lastSeq)
    hello.groupsVersion = InboxGroups.wireVersion
    try await send(.hello(hello))
  }

  func groupReceipt(_ request: String) async throws -> WireError? {
    try await receive { $0.writeResult(request) }
  }

  func receiveGroups() async throws -> InboxGroups {
    try await receive { $0.inboxGroups }
  }
}

private extension ServerFrame {
  var inboxGroups: InboxGroups? {
    guard case let .groups(state) = self else { return nil }
    return state
  }
}
