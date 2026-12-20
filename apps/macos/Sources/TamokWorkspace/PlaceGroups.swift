import Foundation
import TamokClient
import TamokProtocol

/// The sidebar's unpinned places arranged into the user's groups (TAM-186): each group in the host's order with its
/// places in sidebar order, then the places in no group. Pinned places stay pinned, whatever their group.
struct PlaceGrouping: Equatable {
  struct Group: Equatable, Identifiable {
    let definition: InboxGroupDefinition
    let places: [String]

    var id: UUID {
      definition.id
    }
  }

  let groups: [Group]
  let ungrouped: [String]

  static func arrange(_ places: [String], groups: InboxGroups?) -> PlaceGrouping {
    guard let groups, !groups.groups.isEmpty else { return PlaceGrouping(groups: [], ungrouped: places) }
    let known = Set(groups.groups.map(\.id))
    let grouped = groups.groups.map { definition in
      Group(definition: definition, places: places.filter { groups.folders[$0] == definition.id })
    }
    let ungrouped = places.filter { groups.folders[$0].map { !known.contains($0) } ?? true }
    return PlaceGrouping(groups: grouped, ungrouped: ungrouped)
  }
}

/// What a group's header shows even while the group is collapsed, so nothing that needs the user is hidden.
struct PlaceGroupCounts: Equatable {
  var working = 0
  var needsYou = 0

  init(working: Int = 0, needsYou: Int = 0) {
    self.working = working
    self.needsYou = needsYou
  }

  /// Counts the sessions whose folder (`repoRoot`, else `cwd`) is one of `places`, as `InboxGroups` assigns them.
  init(sessions: some Sequence<SessionSummary>, places: [String]) {
    let folders = Set(places)
    for session in sessions {
      guard let folder = session.repoRoot ?? session.cwd, folders.contains(folder) else { continue }
      switch session.state {
      case .working: working += 1
      case .needsYou: needsYou += 1
      case .idle, .done, .failed, .unknown: break
      }
    }
  }

  var text: String? {
    let parts = [
      working > 0 ? "\(working) working" : nil, needsYou > 0 ? "\(needsYou) need\(needsYou == 1 ? "s" : "") you" : nil,
    ].compactMap(\.self)
    return parts.isEmpty ? nil : parts.joined(separator: ", ")
  }
}

/// Why a group change did not happen, for the sidebar's alert.
enum PlaceGroupFailure: Error, Equatable {
  case noHost
  case connection(String)

  var message: String {
    switch self {
    case .noHost: "Groups need this Mac's own host, paired and connected."
    case let .connection(detail): "The host did not save the change: \(detail)"
    }
  }
}

extension Workspace {
  /// The host on this Mac that stores its groups: groups follow the repositories of the Mac they live on, and the
  /// host shares them with every paired client, the iPhone included.
  var groupsHost: WorkspaceHost? {
    localHosts.first { $0.store.groups != nil }
  }

  var placeGroups: InboxGroups? {
    groupsHost?.store.groups
  }

  func placeGrouping(_ places: [String]) -> PlaceGrouping {
    PlaceGrouping.arrange(places, groups: placeGroups)
  }

  func groupCounts(_ group: PlaceGrouping.Group) -> PlaceGroupCounts {
    PlaceGroupCounts(sessions: groupsHost.map { Array($0.store.sessions.values) } ?? [], places: group.places)
  }

  func group(of place: String) -> UUID? {
    placeGroups?.folders[place]
  }

  /// Creates a group and, when `place` is given, moves that place into it.
  func createGroup(named name: String, moving place: String? = nil) async throws(PlaceGroupFailure) {
    let id = try await groupChange { try await $0.createGroup(named: name) }
    if let place {
      try await moveToGroup(place, group: id)
    }
  }

  func renameGroup(_ id: UUID, to name: String) async throws(PlaceGroupFailure) {
    try await groupChange { try await $0.renameGroup(id, to: name) }
  }

  func setGroupTint(_ id: UUID, to tint: InboxGroupTint?) async throws(PlaceGroupFailure) {
    try await groupChange { try await $0.setGroupTint(id, to: tint) }
  }

  /// Its places return to ungrouped. No place, session or file is touched.
  func deleteGroup(_ id: UUID) async throws(PlaceGroupFailure) {
    try await groupChange { try await $0.deleteGroup(id) }
  }

  /// Moves a group one step up (-1) or down (+1).
  func moveGroup(_ id: UUID, by offset: Int) async throws(PlaceGroupFailure) {
    guard let previous = placeGroups?.groups.map(\.id), let index = previous.firstIndex(of: id),
          previous.indices.contains(index + offset) else { return }
    var order = previous
    order.swapAt(index, index + offset)
    try await groupChange { try await $0.reorderGroups(order, previous: previous) }
  }

  func canMoveGroup(_ id: UUID, by offset: Int) -> Bool {
    guard let order = placeGroups?.groups.map(\.id), let index = order.firstIndex(of: id) else { return false }
    return order.indices.contains(index + offset)
  }

  /// Moves a repository or folder into `group`, or back to ungrouped with nil. New sessions there follow it.
  func moveToGroup(_ place: String, group: UUID?) async throws(PlaceGroupFailure) {
    try await groupChange { try await $0.moveGroupMember(.folder(repoId: place), to: group) }
  }

  @discardableResult
  private func groupChange<Result: Sendable>(
    _ change: (HostConnection) async throws -> Result
  ) async throws(PlaceGroupFailure) -> Result {
    guard let connection = groupsHost?.connection else { throw .noHost }
    do {
      return try await change(connection)
    } catch let ConnectionError.server(wire) {
      throw .connection(wire.message)
    } catch {
      throw .connection(String(describing: error))
    }
  }
}
