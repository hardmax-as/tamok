import Foundation
import TamokClient
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct FolderLayoutTests {
  @Test func migrationKeepsSelectionAndBothSidesOfCrossFolderSplits() async throws {
    let domain = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let root = FileManager.default.temporaryDirectory.appending(path: domain)
    let folder = root.appending(path: "A").path
    let missing = root.appending(path: "removed").path
    let first = LocalShell(id: UUID(), folder: folder)
    let second = LocalShell(id: UUID(), folder: folder)
    let other = LocalShell(id: UUID(), folder: missing)
    try defaults.set(JSONEncoder().encode([first, second, other]), forKey: "local.sessions")
    let firstPane = WorkspaceLayout.Pane(key: Workspace.key(for: first.id))
    let otherPane = WorkspaceLayout.Pane(key: Workspace.key(for: other.id))
    let secondPane = WorkspaceLayout.Pane(key: Workspace.key(for: second.id))
    let secondCopy = WorkspaceLayout.Pane(key: Workspace.key(for: second.id))
    // Saved before splits owned their tabs: a cross-folder split, then a selected split of one shell.
    let old = try WorkspaceLayout.legacy([
      .init(first: firstPane, second: otherPane, focusSecond: true),
      .init(first: secondPane, second: secondCopy, focusSecond: true),
    ], index: 1)
    defaults.set(old, forKey: "workspace.pairedLayout")
    func reopen() async -> Workspace {
      let local = LocalWorkspace(defaults: defaults, home: root, zmxCandidates: [])
      let workspace = Workspace(defaults: defaults, local: local)
      await workspace.start(restoring: nil)
      return workspace
    }
    let workspace = await reopen()
    #expect(workspace.layout.splits.map(\.tabs) == [[firstPane, secondPane], [secondCopy]])
    #expect(workspace.layout.focused == secondCopy && workspace.layout.visible == [secondPane, secondCopy])
    #expect(workspace.local?.folder == folder)
    let folderLayout = workspace.layout
    workspace.chooseFolder(missing)
    #expect(workspace.layout.splits.map(\.tabs) == [[otherPane]])
    let reopened = await reopen()
    #expect(reopened.layout.panes == [otherPane] && reopened.folderContext == missing)
    reopened.chooseFolder(folder)
    #expect(reopened.layout == folderLayout)
    #expect(reopened.layout.focused == secondCopy)
    #expect(reopened.local?.terminal == nil)
  }

  @Test func pairedSelectionSurvivesVisitsToALocalFolder() async throws {
    let domain = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let root = FileManager.default.temporaryDirectory.appending(path: domain)
    let localShell = LocalShell(id: UUID(), folder: root.path)
    try defaults.set(JSONEncoder().encode([localShell]), forKey: "local.sessions")
    let local = LocalWorkspace(defaults: defaults, home: root, zmxCandidates: [])
    let fixture = FixtureMachine(id: "paired", name: "Paired")
    let workspace = Workspace(fixtures: [fixture], defaults: defaults, local: local)
    let remote = HostSessionKey(hostId: fixture.identity.id, sessionId: "review")
    let localPane = WorkspaceLayout.Pane(key: Workspace.key(for: localShell.id))
    let remotePane = WorkspaceLayout.Pane(key: remote)
    let old = try WorkspaceLayout.legacy([.init(first: localPane, second: remotePane, focusSecond: true)], index: 0)
    await workspace.start(restoring: old)
    #expect(workspace.folderContext == nil && workspace.selection == remote)
    let paired = workspace.layout
    #expect(paired.panes == [remotePane])
    workspace.chooseFolder(root.path)
    #expect(workspace.layout.panes == [localPane])
    workspace.chooseFolder(root.appending(path: "empty").path)
    #expect(workspace.layout.isEmpty && workspace.layout.splits.count == 1 && local.terminal == nil)
    workspace.showPairedReaders()
    #expect(workspace.layout == paired && workspace.selection == remote)
    #expect(await fixture.rejectedFrameCount == 0)
    await workspace.hosts[0].setConnected(false)
  }
}
