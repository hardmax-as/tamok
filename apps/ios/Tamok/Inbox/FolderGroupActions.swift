import CoreTransferable
import SwiftUI
import TamokClient
import TamokProtocol
import UniformTypeIdentifiers

nonisolated struct FolderGroupDrag: Codable, Sendable, Transferable {
  enum Source: Codable, Sendable { case folder(String), pin(String), group(UUID) }
  let host: String
  let source: Source
  let editor: UUID

  static var transferRepresentation: some TransferRepresentation {
    CodableRepresentation(contentType: .data).visibility(.ownProcess)
  }
}

struct FolderGroupActions {
  let host: HostLink
  let editor: UUID?
  let submit: (HostGroupEdit) -> Void
  private var groups: [InboxGroupDefinition] {
    host.store.inboxGroups.layout.groups
  }

  private func resetLabel(for member: InboxGroupMember) -> String {
    switch member {
    case .folder: "Ungrouped"
    case .pinnedSession: "Follow folder"
    }
  }

  func destinations(_ member: InboxGroupMember) -> some View {
    Menu("Move to group…", systemImage: "folder") {
      ForEach(groups) { group in Button(group.name) { submit(.move(member, group.id)) } }
      Button(resetLabel(for: member)) { submit(.move(member, nil)) }
    }
    .disabled(!host.store.inboxGroups.canEdit)
  }

  @ViewBuilder func voiceOverMoves(_ member: InboxGroupMember) -> some View {
    if host.store.inboxGroups.canEdit {
      ForEach(groups) { group in Button("Move to \(group.name)") { submit(.move(member, group.id)) } }
      Button(resetLabel(for: member)) { submit(.move(member, nil)) }
    }
  }

  func reorder(_ group: UUID, by offset: Int) {
    let previous = groups.map(\.id)
    var order = previous
    guard let index = order.firstIndex(of: group), order.indices.contains(index + offset) else { return }
    order.swapAt(index, index + offset)
    submit(.reorder(order, previous: previous))
  }

  func drop(_ drag: FolderGroupDrag?, on target: UUID?) -> Bool {
    guard let drag, host.store.inboxGroups.canEdit, drag.host == host.id, drag.editor == editor else { return false }
    switch drag.source {
    case let .folder(path): submit(.move(.folder(repoId: path), target))
    case let .pin(id): submit(.move(.pinnedSession(sessionId: id), target))
    case let .group(id):
      let previous = groups.map(\.id)
      var order = previous
      guard let target, id != target, let from = order.firstIndex(of: id),
            let to = order.firstIndex(of: target) else { return false }
      order.insert(order.remove(at: from), at: to)
      submit(.reorder(order, previous: previous))
    }
    return true
  }
}

extension View {
  @ViewBuilder func groupDropTarget(_ id: UUID?, actions: FolderGroupActions) -> some View {
    if actions.editor != nil {
      Group {
        if let id {
          groupDraggable(.group(id), actions: actions)
            .accessibilityAction(named: "Move group up") { actions.reorder(id, by: -1) }
            .accessibilityAction(named: "Move group down") { actions.reorder(id, by: 1) }
        } else {
          self
        }
      }
      .dropDestination(for: FolderGroupDrag.self) { items, _ in
        _ = actions.drop(items.first, on: id)
      }
    } else {
      self
    }
  }

  @ViewBuilder func groupDraggable(_ source: FolderGroupDrag.Source, actions: FolderGroupActions?) -> some View {
    if let actions, let editor = actions.editor, actions.host.store.inboxGroups.canEdit {
      draggable(FolderGroupDrag(host: actions.host.id, source: source, editor: editor))
    } else {
      self
    }
  }

  @ViewBuilder func folderMoveActions(_ path: String?, actions: FolderGroupActions?) -> some View {
    if let path, let actions {
      let member = InboxGroupMember.folder(repoId: path)
      contextMenu { actions.destinations(member) }
        .accessibilityActions { actions.voiceOverMoves(member) }
        .groupDraggable(.folder(path), actions: actions)
    } else {
      self
    }
  }
}

extension EnvironmentValues {
  @Entry var folderGroupActions: FolderGroupActions?
}
