import AppKit
import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

@Suite("Detached Terminal Windows")
@MainActor
struct DetachedWindowTests {
  private struct WorkspaceFixture {
    let workspace: Workspace
    let local: LocalWorkspace
    let folder: String
  }

  private struct ShellFixture {
    let shell: LocalShell
    let terminal: LocalTerminal
    let pane: WorkspaceLayout.Pane
  }

  private func makeWorkspace() throws -> WorkspaceFixture {
    let suite = "local.tamok.test.detached.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    let home = FileManager.default.temporaryDirectory.appending(path: "detached-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    let local = LocalWorkspace(defaults: defaults, home: home, zmxCandidates: [], agentDirectories: [])
    let workspace = Workspace(defaults: defaults, local: local)
    return WorkspaceFixture(workspace: workspace, local: local, folder: home.path)
  }

  private func addLiveShell(to fixture: WorkspaceFixture) throws -> ShellFixture {
    let shell = LocalShell(id: UUID(), folder: fixture.folder, socket: nil, agent: .claude, backend: .rosta)
    fixture.local.appendSession(shell)
    let terminal = fixture.local.makeTerminalView(for: shell, show: false)
    fixture.workspace.openLocalTab(shell)
    let pane = try #require(fixture.workspace.layout.focused)
    return ShellFixture(shell: shell, terminal: terminal, pane: pane)
  }

  @Test("TabTearOffGeometry detaches outside window or far below tab bar, never on accepted drops")
  func tearOffGeometryRules() {
    let window = CGRect(x: 100, y: 100, width: 1000, height: 700)
    let tabBar = CGRect(x: 350, y: 740, width: 750, height: 32)

    // Dragged outside the window on any edge -> detach.
    #expect(TabTearOffGeometry.shouldDetach(
      dropScreenPoint: CGPoint(x: 50, y: 500),
      sourceWindowFrame: window,
      tabBarScreenFrame: tabBar,
      acceptedInsideApp: false
    ))
    #expect(TabTearOffGeometry.shouldDetach(
      dropScreenPoint: CGPoint(x: 1200, y: 500),
      sourceWindowFrame: window,
      tabBarScreenFrame: tabBar,
      acceptedInsideApp: false
    ))

    // Dropped slightly below the tab bar (missed reorder slot) -> stay docked.
    #expect(!TabTearOffGeometry.shouldDetach(
      dropScreenPoint: CGPoint(x: 500, y: 700),
      sourceWindowFrame: window,
      tabBarScreenFrame: tabBar,
      acceptedInsideApp: false
    ))

    // Maximized window: dragged > 96 pt below tab bar -> detach.
    #expect(TabTearOffGeometry.shouldDetach(
      dropScreenPoint: CGPoint(x: 500, y: tabBar.minY - TabTearOffGeometry.verticalTearOffDistance - 10),
      sourceWindowFrame: window,
      tabBarScreenFrame: tabBar,
      acceptedInsideApp: false
    ))

    // Accepted intra-app drop -> never detach.
    #expect(!TabTearOffGeometry.shouldDetach(
      dropScreenPoint: CGPoint(x: 10, y: 10),
      sourceWindowFrame: window,
      tabBarScreenFrame: tabBar,
      acceptedInsideApp: true
    ))
  }

  @Test("TabTearOffGeometry clamps popped-out window frame inside visible screen bounds")
  func tearOffWindowFrameClamping() {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let frame = TabTearOffGeometry.windowFrame(
      size: CGSize(width: 820, height: 540),
      centeredUnder: CGPoint(x: 1420, y: 50),
      visibleScreenFrame: screen
    )
    #expect(frame.minX >= screen.minX)
    #expect(frame.maxX <= screen.maxX)
    #expect(frame.minY >= screen.minY)
    #expect(frame.maxY <= screen.maxY)
  }

  @Test("Moving a local tab to a new window and returning it keeps the exact live LocalTerminal")
  func detachAndReturnPreservesLiveTerminal() throws {
    let fixture = try makeWorkspace()
    let workspace = fixture.workspace
    let local = fixture.local
    let folder = fixture.folder
    let item = try addLiveShell(to: fixture)
    let shell = item.shell
    let terminal = item.terminal
    let pane = item.pane

    var openedIDs: [UUID] = []
    var raisedMainCount = 0
    workspace.openDetachedWindow = { openedIDs.append($0) }
    workspace.bringMainWindowToFront = { raisedMainCount += 1 }

    #expect(workspace.canDetach(paneID: pane.id))
    let dropPoint = CGPoint(x: 1400, y: 600)
    let detached = workspace.moveTabToNewWindow(pane.id, at: dropPoint)

    #expect(detached?.id == pane.id)
    #expect(detached?.folder == folder)
    #expect(openedIDs == [pane.id])
    #expect(workspace.layout.panes.isEmpty)
    #expect(workspace.detachedTabs[pane.id]?.pane == pane)
    #expect(local.detachedShellIDs.contains(shell.id))
    // The live terminal instance must stay attached with zero reconnect.
    #expect(local.attachment(for: shell.id) === terminal)
    #expect(workspace.consumeDetachedScreenPoint(for: pane.id) == dropPoint)
    #expect(workspace.consumeDetachedScreenPoint(for: pane.id) == nil)

    // Selecting the session from the sidebar focuses its detached window instead of duplicating it.
    workspace.select(Workspace.key(for: shell.id))
    #expect(openedIDs == [pane.id, pane.id])
    #expect(workspace.layout.panes.isEmpty)

    // Returning docks the exact pane back into its folder and keeps the live terminal intact.
    workspace.returnDetachedTab(pane.id, activateMain: true)
    #expect(workspace.detachedTabs.isEmpty)
    #expect(local.detachedShellIDs.isEmpty)
    #expect(workspace.layout.focused?.id == pane.id)
    #expect(local.attachment(for: shell.id) === terminal)
    #expect(raisedMainCount == 1)
  }

  @Test("Closing a detached window via red button returns the tab; explicit Close Tab detaches it")
  func redButtonReturnsVsExplicitClose() throws {
    let fixture = try makeWorkspace()
    let workspace = fixture.workspace
    let local = fixture.local
    let item = try addLiveShell(to: fixture)
    let shell = item.shell
    let terminal = item.terminal
    let pane = item.pane

    var raisedMainCount = 0
    workspace.bringMainWindowToFront = { raisedMainCount += 1 }

    // 1. Red close button -> returns tab back into its folder without stealing focus or dropping terminal.
    #expect(workspace.moveTabToNewWindow(pane.id) != nil)
    workspace.handleDetachedWindowClosed(pane.id)
    #expect(workspace.detachedTabs.isEmpty)
    #expect(workspace.layout.panes.contains(where: { $0.id == pane.id }))
    #expect(local.attachment(for: shell.id) === terminal)
    #expect(raisedMainCount == 0)

    // 2. Explicit Close Tab -> detaches attachment and does NOT re-dock when window closes.
    #expect(workspace.moveTabToNewWindow(pane.id) != nil)
    workspace.closeDetachedTab(pane.id)
    #expect(workspace.detachedTabs.isEmpty)
    #expect(local.attachment(for: shell.id) == nil)
    workspace.handleDetachedWindowClosed(pane.id)
    #expect(workspace.layout.panes.isEmpty)
  }

  @Test("Persisting layout includes detached tabs and termination suppresses close-to-return")
  func persistenceAndTerminationSafety() throws {
    let fixture = try makeWorkspace()
    let workspace = fixture.workspace
    let folder = fixture.folder
    let pane = try addLiveShell(to: fixture).pane

    #expect(workspace.moveTabToNewWindow(pane.id) != nil)
    #expect(workspace.layout.panes.isEmpty)

    let merged = workspace.contextsIncludingDetached()
    #expect(merged.folders[folder]?.panes.contains(where: { $0.id == pane.id }) == true)

    workspace.isTerminating = true
    workspace.handleDetachedWindowClosed(pane.id)
    #expect(workspace.detachedTabs[pane.id] != nil)
  }

  @Test("Blank tabs cannot detach; paired tabs detach and restore replacing empty placeholder")
  func blankAndPairedTabDetachRules() throws {
    let workspace = Workspace(fixtures: Workspace.fixtures)
    // Initial blank paired tab cannot detach.
    #expect(!workspace.canDetach())
    #expect(workspace.moveTabToNewWindow() == nil)

    let key = HostSessionKey(hostId: "ridge", sessionId: "session-1")
    workspace.layout.select(key)
    let paneID = try #require(workspace.layout.focused?.id)
    #expect(workspace.canDetach(paneID: paneID))

    let detached = workspace.moveTabToNewWindow(paneID)
    #expect(detached?.id == paneID)
    #expect(detached?.folder == nil)
    // Paired layout keeps one blank placeholder pane while detached.
    #expect(workspace.layout.panes.count == 1)
    #expect(workspace.layout.focused?.key == nil)

    // Returning replaces the blank placeholder rather than leaving an empty tab behind.
    workspace.returnDetachedTab(paneID, activateMain: false)
    #expect(workspace.layout.panes.count == 1)
    #expect(workspace.layout.focused?.id == paneID)
    #expect(workspace.layout.focused?.key == key)
  }
}
