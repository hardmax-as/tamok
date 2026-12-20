import Foundation
import Synchronization
@testable import TamokClient
import TamokProtocol
import Testing

/// Inbox groups from the client's side (TAM-186): asked for in the hello, kept in the store, changed by writes.
extension HostConnectionTests {
  @Test(arguments: [false, true])
  func groupsAreAskedForOnlyWhenConfigured(wanted: Bool) async throws {
    let factory = FakeHostFactory { _, _ in .snapshot(seq: 1, sessions: []) }
    var configuration = Fixtures.fast
    configuration.wantsGroups = wanted
    let store = HostStore()
    let connection = HostConnection(store: store, deviceId: "paired", configuration: configuration) { factory.make() }
    await connection.start()
    try #require(await eventually { store.connection == .live })
    let transport = try #require(factory.all.first)
    let hello = try #require(await hellos(transport).first)
    #expect(hello.groupsVersion == (wanted ? InboxGroups.wireVersion : nil))
    await connection.stop()
  }

  @Test func groupWritesWaitForTheHostAndEachSnapshotReplacesTheStore() async throws {
    let host = Mutex(InboxGroups())
    let factory = FakeHostFactory(script: { _ in
      (nil, { frame in
        switch frame {
        case .hello: return [.snapshot(seq: 1, sessions: []), .groups(host.withLock { $0 })]
        case let .createGroup(id, group):
          let groups = host.withLock { $0.groups.append(group); return $0 }
          return [.groups(groups), .writeResult(requestId: id, error: nil)]
        case let .moveGroupMember(id, .folder(repoId), group):
          let groups = host.withLock { $0.folders[repoId] = group; return $0 }
          return [.groups(groups), .writeResult(requestId: id, error: nil)]
        case let .deleteGroup(id, _):
          return [.writeResult(requestId: id, error: WireError(code: .refused, message: "No such group"))]
        default: return []
        }
      })
    })
    var configuration = Fixtures.fast
    configuration.wantsGroups = true
    let store = HostStore()
    let connection = HostConnection(store: store, deviceId: "mac", configuration: configuration) { factory.make() }
    await connection.start()
    try #require(await eventually { store.groups == InboxGroups() })

    let id = try await connection.createGroup(named: "Programming projects", tint: .slate)
    try await connection.moveGroupMember(.folder(repoId: "/dev/app"), to: id)
    try #require(await eventually { store.groups?.folders["/dev/app"] == id })
    #expect(store.groups?.groups == [InboxGroupDefinition(id: id, name: "Programming projects", tint: .slate)])
    await #expect(throws: ConnectionError.server(WireError(code: .refused, message: "No such group"))) {
      try await connection.deleteGroup(UUID())
    }
    let sent = try await #require(factory.all.first).sent
    #expect(sent.contains {
      if case let .createGroup(_, group) = $0 {
        group.id == id
      } else {
        false
      }
    })
    await connection.stop()
    store.reset()
    #expect(store.groups == nil)
  }

  @Test func reorderGroupsIfCurrentSendsPreviousOrderAndRefusesStaleMoves() async throws {
    let first = InboxGroupDefinition(id: UUID(), name: "First")
    let second = InboxGroupDefinition(id: UUID(), name: "Second")
    let host = Mutex(InboxGroups(groups: [first, second]))
    let factory = FakeHostFactory(script: { _ in
      (nil, { frame in
        switch frame {
        case .hello: return [.snapshot(seq: 1, sessions: []), .groups(host.withLock { $0 })]
        case let .reorderGroupsIfCurrent(id, previous, order):
          let updated = host.withLock { state -> InboxGroups? in
            guard previous == state.groups.map(\.id) else { return nil }
            state.groups = order.compactMap { target in state.groups.first { $0.id == target } }
            return state
          }
          guard let updated else {
            return [.writeResult(requestId: id, error: WireError(code: .refused, message: "Order changed"))]
          }
          return [.groups(updated), .writeResult(requestId: id, error: nil)]
        default: return []
        }
      })
    })
    var configuration = Fixtures.fast
    configuration.wantsGroups = true
    let store = HostStore()
    let connection = HostConnection(store: store, deviceId: "mac", configuration: configuration) { factory.make() }
    await connection.start()
    try #require(await eventually { store.groups?.groups.map(\.id) == [first.id, second.id] })

    try await connection.reorderGroups([second.id, first.id], previous: [first.id, second.id])
    try #require(await eventually { store.groups?.groups.map(\.id) == [second.id, first.id] })
    await #expect(throws: ConnectionError.server(WireError(code: .refused, message: "Order changed"))) {
      try await connection.reorderGroups([first.id, second.id], previous: [first.id, second.id])
    }
    let sent = try await #require(factory.all.first).sent
    #expect(sent.contains {
      if case let .reorderGroupsIfCurrent(_, previous, order) = $0 {
        previous == [first.id, second.id] && order == [second.id, first.id]
      } else {
        false
      }
    })
    await connection.stop()
  }
}

/// A received layout is kept within the host's limits, member mappings included (TAM-186).
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct InboxGroupsReceiptTests {
  @Test func aSnapshotAboveTheLimitsKeepsAtMostTheCappedMembersOfKeptGroups() throws {
    let definitions = (0 ..< InboxGroups.maxGroups + 6).map { InboxGroupDefinition(id: UUID(), name: "Group \($0)") }
    let first = definitions[0].id
    let dropped = definitions[InboxGroups.maxGroups].id
    var folders: [String: UUID] = [:]
    for index in 0 ..< InboxGroups.maxMembers + 88 {
      folders[String(format: "/dev/%04d", index)] = first
    }
    // Mappings to a definition the cap removes go, even when they sort first.
    folders["/dev/!dropped"] = dropped
    let pinned = ["session-a": first, "session-b": dropped]
    let store = HostStore()
    store.applyRepoFrame(.groups(InboxGroups(groups: definitions, folders: folders, pinnedSessions: pinned)))
    let kept = try #require(store.groups)
    #expect(kept.groups == Array(definitions.prefix(InboxGroups.maxGroups)))
    #expect(kept.folders.count == InboxGroups.maxMembers)
    #expect(kept.folders["/dev/!dropped"] == nil && kept.folders["/dev/0000"] == first)
    #expect(kept.folders[String(format: "/dev/%04d", InboxGroups.maxMembers)] == nil)
    // Folders use the whole budget here, so no pinned-session mapping is kept.
    #expect(kept.pinnedSessions.isEmpty)

    let small = InboxGroups(groups: definitions, folders: ["/dev/app": first], pinnedSessions: pinned)
    store.applyRepoFrame(.groups(small))
    #expect(store.groups?.folders == ["/dev/app": first] && store.groups?.pinnedSessions == ["session-a": first])
  }
}
