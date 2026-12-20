import Foundation
import TamokProtocol

extension ClientConnection {
  func connectGroups(version: Int?) async {
    groupsEnabled = version == InboxGroups.wireVersion
    if groupsEnabled {
      await server.groups.connect(id, outbox: outbox)
    }
  }

  func handleGroups(_ frame: ClientFrame) async {
    switch frame {
    case let .listGroups(id):
      await listGroups(id)
    case let .createGroup(id, group):
      await updateGroups(id, detail: "create", name: group.name) { $0.groups.append(group) }
    case let .renameGroup(id, group, name):
      await updateGroups(id, detail: "rename", name: name) { state in
        let index = try state.index(of: group)
        state.groups[index].name = name
      }
    case let .setGroupTint(id, group, tint):
      await updateGroups(id, detail: "tint") { state in
        let index = try state.index(of: group)
        state.groups[index].tint = tint
      }
    case let .deleteGroup(id, group):
      await updateGroups(id, detail: "delete") { try $0.delete(group) }
    case let .reorderGroups(id, order):
      // Legacy frames carry no previous order. They can only confirm the layout already on the host.
      await updateGroups(id, detail: "reorder") { [outbox] state in
        outbox.yield(.groups(state))
        guard order == state.groups.map(\.id) else {
          throw WireError(code: .refused, message: "Update the app to change the group order.")
        }
      }
    case let .reorderGroupsIfCurrent(id, previous, order):
      await updateGroups(id, detail: "reorder") { try $0.reorder(order, previous: previous) }
    case let .moveGroupMember(id, member, group):
      await updateGroups(id, detail: "move") { try $0.move(member, to: group) }
    default: break
    }
  }

  private func listGroups(_ id: String) async {
    guard supportsGroups(request: id) else { return }
    do {
      try await requirePairedDevice()
      try await server.groups.list(to: outbox)
      outbox.yield(.writeResult(requestId: String(id.prefix(128)), error: nil))
    } catch {
      outbox.yield(.writeResult(requestId: String(id.prefix(128)), error: Self.wireError(error)))
    }
  }

  private func supportsGroups(request: String) -> Bool {
    guard groupsEnabled else {
      outbox.yield(.writeResult(
        requestId: String(request.prefix(128)),
        error: WireError(code: .notSupported, message: "This connection has not negotiated inbox groups")
      ))
      return false
    }
    return true
  }

  private func updateGroups(
    _ requestId: String, detail: String, name: String = "",
    change: @escaping @Sendable (inout InboxGroups) throws -> Void
  ) async {
    guard supportsGroups(request: requestId) else { return }
    await write(
      requestId: requestId, sessionId: "host-groups", kind: .updateGroups, byteCount: name.utf8.count, detail: detail
    ) {
      try await self.server.groups.update(change)
    }
  }
}
