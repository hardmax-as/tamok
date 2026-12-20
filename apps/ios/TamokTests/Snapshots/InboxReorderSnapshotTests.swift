import SwiftUI
@testable import Tamok
import TamokClient
import Testing

@Suite(.timeLimit(.minutes(5)))
struct InboxReorderSnapshotTests {
  @Test func manuallyOrderedPinsAndFolders() throws {
    let fixture = InboxReorderFixture()
    let layout = try fixture.layout(order: fixture.reordered())
    let moves = InboxMoveControls(layout: layout) { _, _ in }
    let model = AppModel(
      credentialStore: InMemoryCredentialStore(), hostStore: InMemoryHostRecordStore(), pushKeys: nil
    )
    let view = VStack(spacing: 6) {
      ForEach(layout.groups) { group in
        InboxGroupView(
          group: group, collapsed: group.kind != .pinned, now: fixture.now, merged: fixture.inbox, pinned: [],
          openStart: { _ in }, toggleCollapsed: {}, toggleFavourite: { _ in }, togglePin: { _ in }, moves: moves
        )
      }
    }
    .padding()
    .environment(model)
    TamokSnapshot.assert(view, named: "reordered", appearance: .light, height: 500)
  }
}
