import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct HostGroupModelTests {
  @Test func editsPreviewUntilReceiptAndRefusalKeepsAnotherClientsSnapshot() async throws {
    let store = HostStore()
    let group = InboxGroupDefinition(id: UUID(), name: "Projects")
    let other = InboxGroupDefinition(id: UUID(), name: "Notes")
    let state = InboxGroups(groups: [group])
    let factory = FakeHostFactory { _ in
      (nil, { frame in
        if case let .hello(hello) = frame, hello.groupsVersion == InboxGroups.wireVersion {
          return [.groups(state)]
        }
        return []
      })
    }
    var config = HostConnection.Configuration()
    config.wantsGroups = true
    let connection = HostConnection(store: store, deviceId: "phone", configuration: config) { factory.make() }
    await connection.start()
    try #require(await eventually { store.inboxGroups.canEdit })
    let wire = try #require(factory.all.first)
    let model = store.inboxGroups
    let edit = Task { try await model.edit(.move(.folder(repoId: "/one"), group.id), send: connection.editGroups) }
    try #require(await eventually {
      await wire.sent.contains {
        if case .moveGroupMember = $0 {
          true
        } else {
          false
        }
      }
    })
    #expect(model.layout.folders["/one"] == group.id)
    #expect(!model.canEdit)
    let id = try #require(await wire.sent.compactMap { frame -> String? in
      if case let .moveGroupMember(id, .folder("/one"), target) = frame, target == group.id {
        return id
      }
      return nil
    }.first)
    let remote = InboxGroups(groups: [other], folders: ["/two": other.id])
    await wire.deliver(.groups(remote))
    try #require(await eventually { model.layout.folders["/two"] == other.id })
    #expect(model.layout.folders["/one"] == nil)
    let refusal = WireError(code: .refused, message: "Group edit refused")
    await wire.deliver(.writeResult(requestId: id, error: refusal))
    await #expect(throws: ConnectionError.server(refusal)) { try await edit.value }
    #expect(model.layout == remote)
    #expect(model.canEdit)
    await connection.stop()
    #expect(!model.canEdit)
  }

  @Test func acknowledgedChangesUseTheHostOrderAndOldHostsOfferNoEdits() async throws {
    let store = HostStore()
    let live = UUID()
    store.setConnection(.live, liveID: live)
    #expect(!store.inboxGroups.canEdit)
    let group = InboxGroupDefinition(id: UUID(), name: "Projects")
    store.apply(.groups(InboxGroups()))
    try await store.inboxGroups.edit(.create(group)) { _, connection in
      #expect(connection == live)
      #expect(store.inboxGroups.layout.groups == [group])
      store.apply(.groups(InboxGroups(groups: [group])))
    }
    #expect(store.inboxGroups.layout.groups == [group])
    store.setConnection(.idle)
    #expect(store.inboxGroups.layout.groups == [group])
    #expect(!store.inboxGroups.canEdit)
    store.setConnection(.live, liveID: UUID())
    #expect(store.inboxGroups.layout.groups.isEmpty)
    await #expect(throws: ConnectionError.notConnected) {
      try await store.inboxGroups.edit(.delete(group.id)) { _, _ in Issue.record("Edit sent to an older host") }
    }
    store.reset()
    #expect(!store.inboxGroups.canEdit && store.inboxGroups.layout.groups.isEmpty)
  }
}
