import SwiftUI
import UniformTypeIdentifiers

extension InboxOrderItem: Transferable {
  nonisolated static var transferRepresentation: some TransferRepresentation {
    CodableRepresentation(contentType: UTType(exportedAs: "com.hardmax.tamok.inbox-item", conformingTo: .data))
      .visibility(.ownProcess)
  }
}

struct InboxMoveControls {
  var layout: InboxReorderLayout
  var move: (InboxOrderItem, InboxOrderItem) -> Void
}

extension View {
  /// Pinned rows and folder headers are full-width and directly draggable without permanent trailing grips,
  /// preserving `.contextMenu` (`Unpin`) and VoiceOver `Move up` / `Move down` actions.
  @ViewBuilder func inboxMoves(_ item: InboxOrderItem?, controls: InboxMoveControls?) -> some View {
    let peers = item.flatMap { controls?.layout.peers(of: $0) } ?? []
    if let controls, let item, peers.count > 1, let index = peers.firstIndex(of: item) {
      accessibilityActions {
        if index > 0 {
          Button("Move up") { controls.move(item, peers[index - 1]) }
        }
        if index + 1 < peers.count {
          Button("Move down") { controls.move(item, peers[index + 1]) }
        }
      }
      .contentShape(.rect)
      .draggable(item)
      .dropDestination(for: InboxOrderItem.self) { items, _ in
        if let source = items.first, peers.contains(source) {
          controls.move(source, item)
        }
      }
    } else {
      self
    }
  }
}
