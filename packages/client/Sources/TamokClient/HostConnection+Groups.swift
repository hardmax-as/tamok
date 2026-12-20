import Foundation
import TamokProtocol

/// Inbox groups (TAM-186). Each call waits for the host's `writeResult`; the host then sends every client that
/// asked for groups a new `groups` snapshot, which replaces `HostStore.groups`.
public extension HostConnection {
  /// Creates a group with a new ID and returns it.
  @discardableResult
  func createGroup(named name: String, tint: InboxGroupTint? = nil) async throws(ConnectionError) -> UUID {
    let group = InboxGroupDefinition(id: UUID(), name: name, tint: tint)
    try await groupWrite { .createGroup(requestId: $0, group: group) }
    return group.id
  }

  func renameGroup(_ id: UUID, to name: String) async throws(ConnectionError) {
    try await groupWrite { .renameGroup(requestId: $0, groupId: id, name: name) }
  }

  func setGroupTint(_ id: UUID, to tint: InboxGroupTint?) async throws(ConnectionError) {
    try await groupWrite { .setGroupTint(requestId: $0, groupId: id, tint: tint) }
  }

  func deleteGroup(_ id: UUID) async throws(ConnectionError) {
    try await groupWrite { .deleteGroup(requestId: $0, groupId: id) }
  }

  /// `ids` is the complete new order.
  func reorderGroups(_ ids: [UUID]) async throws(ConnectionError) {
    try await groupWrite { .reorderGroups(requestId: $0, groupIds: ids) }
  }

  /// `ids` is the complete new order, applied only when the host still holds `previous`.
  func reorderGroups(_ ids: [UUID], previous: [UUID]) async throws(ConnectionError) {
    try await groupWrite { .reorderGroupsIfCurrent(requestId: $0, previous: previous, groupIds: ids) }
  }

  /// Moves a folder (or a pinned session) into `group`, or back to ungrouped with nil.
  func moveGroupMember(_ member: InboxGroupMember, to group: UUID?) async throws(ConnectionError) {
    try await groupWrite { .moveGroupMember(requestId: $0, member: member, groupId: group) }
  }

  private func groupWrite(_ frame: (String) -> ClientFrame) async throws(ConnectionError) {
    let id = UUID().uuidString
    try await write(frame(id), id: id, pending: nil)
  }
}
