import Foundation
import Observation
import Synchronization
@testable import TamokWorkspace
import Testing

/// SwiftUI runs a view's body again when an observable value read in that body changes. These tests read a
/// body the same way, inside `withObservationTracking`, and check which changes reach it.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct WorkspaceUpdateTests {
  /// A tab switch updates the readers and the small views that follow the focused tab, not the whole window
  /// with its sidebar, toolbar and sheets.
  @Test func tabSwitchLeavesTheWindowBodyAlone() async throws {
    let domain = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    let root = FileManager.default.temporaryDirectory.appending(path: domain)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer {
      defaults.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: root)
    }
    let shells = (0 ..< 3).map { _ in LocalShell(id: UUID(), folder: root.path) }
    try defaults.set(JSONEncoder().encode(shells), forKey: "local.sessions")
    let workspace = Workspace(local: LocalWorkspace(defaults: defaults, home: root, zmxCandidates: []))
    await workspace.start(restoring: nil)
    workspace.chooseFolder(root.path)
    for shell in shells {
      workspace.select(Workspace.key(for: shell.id))
    }
    try #require(workspace.layout.splits.map(\.tabs.count) == [3])
    try #require(workspace.selection == Workspace.key(for: shells[2].id))

    let body = Invalidation { _ = WorkspaceView(workspace: workspace).body }
    let rows = Invalidation { _ = SessionSidebarRows(workspace: workspace, mode: .folder).body }
    let focus = Invalidation { _ = workspace.layout.focused?.id }
    // The Readers menu's Select Tab, which the tab-switch benchmark presses.
    workspace.layout.selectTab(number: 1)
    #expect(workspace.selection == Workspace.key(for: shells[0].id))
    #expect(focus.fired, "the switch is observable")
    #expect(!body.fired, "a tab switch runs the window's body again")
    #expect(!rows.fired, "a tab switch groups the sidebar's sessions again")

    // The window still follows what it lists itself, such as the remote Macs under the sidebar.
    let hostsBody = Invalidation { _ = WorkspaceView(workspace: workspace).body }
    await workspace.openFixtures()
    #expect(hostsBody.fired)
    for host in workspace.hosts {
      await host.setConnected(false)
    }
  }
}

/// Records whether anything read in `read` changed afterwards. Observation calls `onChange` once, on the
/// thread that makes the change.
private final nonisolated class Invalidation: Sendable {
  private let changed = Mutex(false)

  var fired: Bool {
    changed.withLock { $0 }
  }

  init(_ read: () -> Void) {
    withObservationTracking(read) { [self] in
      changed.withLock { $0 = true }
    }
  }
}
