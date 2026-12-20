import Foundation
import Observation
import TamokProtocol

public nonisolated enum HostGroupEdit: Sendable {
  case create(InboxGroupDefinition)
  case rename(UUID, String)
  case tint(UUID, InboxGroupTint?)
  case delete(UUID)
  case reorder([UUID], previous: [UUID])
  case move(InboxGroupMember, UUID?)

  func frame(id: String) -> ClientFrame {
    switch self {
    case let .create(group): .createGroup(requestId: id, group: group)
    case let .rename(group, name): .renameGroup(requestId: id, groupId: group, name: name)
    case let .tint(group, tint): .setGroupTint(requestId: id, groupId: group, tint: tint)
    case let .delete(group): .deleteGroup(requestId: id, groupId: group)
    case let .reorder(order, previous): .reorderGroupsIfCurrent(requestId: id, previous: previous, groupIds: order)
    case let .move(member, group): .moveGroupMember(requestId: id, member: member, groupId: group)
    }
  }

  func preview(on state: inout InboxGroups) {
    switch self {
    case let .create(group):
      if !state.groups.contains(where: { $0.id == group.id }) {
        state.groups.append(group)
      }
    case let .rename(id, name):
      if let i = state.groups.firstIndex(where: { $0.id == id }) {
        state.groups[i].name = name
      }
    case let .tint(id, tint):
      if let i = state.groups.firstIndex(where: { $0.id == id }) {
        state.groups[i].tint = tint
      }
    case let .delete(id):
      state.groups.removeAll { $0.id == id }
      state.folders = state.folders.filter { $0.value != id }
      state.pinnedSessions = state.pinnedSessions.filter { $0.value != id }
    case let .reorder(ids, previous):
      if previous == state.groups.map(\.id), ids.count == previous.count, Set(ids) == Set(previous) {
        state.groups = ids.compactMap { id in state.groups.first { $0.id == id } }
      }
    case let .move(member, group):
      state.assign(member, to: group)
    }
  }
}

private extension InboxGroups {
  nonisolated mutating func assign(_ member: InboxGroupMember, to group: UUID?) {
    if let group, !groups.contains(where: { $0.id == group }) {
      return
    }
    switch member {
    case let .folder(path): folders[path] = group
    case let .pinnedSession(id): pinnedSessions[id] = group
    }
  }
}

@Observable
public final class HostGroupModel {
  private var confirmed = InboxGroups()
  private var pending: (id: UUID, edit: HostGroupEdit)?
  public private(set) var liveID: UUID?
  public var canEdit: Bool {
    liveID != nil && pending == nil
  }

  public var layout: InboxGroups {
    var result = confirmed
    pending?.edit.preview(on: &result)
    return result
  }

  func receive(_ state: InboxGroups, liveID: UUID?) {
    confirmed = state
    self.liveID = liveID
  }

  func disconnected() {
    liveID = nil
    pending = nil
  }

  public func edit(
    _ edit: HostGroupEdit, send: (HostGroupEdit, UUID) async throws(ConnectionError) -> Void
  ) async throws(ConnectionError) {
    guard let liveID, pending == nil else { throw .notConnected }
    let id = UUID()
    pending = (id, edit)
    defer {
      if pending?.id == id {
        pending = nil
      }
    }
    try await send(edit, liveID)
  }
}

public extension HostConnection {
  func editGroups(_ edit: HostGroupEdit, liveID: UUID) async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(edit.frame(id: id), id: id, pending: nil, expectedLiveID: liveID)
  }
}
