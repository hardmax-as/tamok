import Foundation
import SwiftUI
import TamokClient
@testable import TamokWorkspace
import Testing

@Suite(.timeLimit(.minutes(5)))
struct WorkspaceMenuTests {
  @Test func commandsFollowTheFocusedCheckoutAndPlainFolder() async throws {
    let domain = UUID().uuidString
    let root = URL(filePath: "/private/tmp/t111-" + domain)
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer {
      defaults.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: root)
    }
    let fixture = try WorktreeFixture(root: root)
    let shell = LocalShell(id: UUID(), folder: fixture.sibling.path)
    let local = try localWorkspace(defaults: defaults, fixture: fixture, shell: shell)
    let workspace = Workspace(local: local)
    var drafts: [LocalWorktreeDraft] = []
    var starts: [String] = []
    var reveals: [URL] = []
    let launch: @MainActor (Workspace, String) -> Void = { target, path in
      #expect(target === workspace)
      starts.append(path)
    }
    workspace.addFolder { target in
      #expect(target === workspace)
      target.chooseFolder(root.path)
      local.rememberFolder(root.path)
    }
    #expect(!workspace.canStartTerminal)
    workspace.newTerminalTab(launch: launch)
    await local.refresh()
    #expect(workspace.canStartTerminal && !workspace.canCreateWorktree)
    workspace.newWorktree { drafts.append($0) }
    workspace.newTerminalTab(launch: launch)
    workspace.chooseFolder(fixture.main.path)
    #expect(workspace.canCreateWorktree)
    workspace.select(Workspace.key(for: shell.id))
    #expect(workspace.canCreateWorktree && workspace.canStartTerminal)
    #expect(workspace.terminalTabShortcut?.key == "t" && workspace.terminalTabShortcut?.modifiers == .command)
    #expect(workspace.readerTabShortcut == nil)
    #expect(Workspace.worktreeShortcut.key == "n" && Workspace.worktreeShortcut
      .modifiers == .command)
    workspace.reveal { reveals.append($0) }
    workspace.newWorktree { drafts.append($0) }
    workspace.newTerminalTab(launch: launch)
    #expect(starts == [root.path, fixture.sibling.path])
    #expect(reveals.map(\.path) == [fixture.sibling.path])
    #expect(drafts.map(\.repo.id) == [fixture.main.path])
    let added = root.appending(path: "new tree")
    try fixture.git(["worktree", "add", "-b", "new-tree", "--", added.path])
    await workspace.refreshWorktrees()
    #expect(local.repository(forCheckout: added.path)?.id == fixture.main.path, "repos: \(local.repos.map(\.id))")
    #expect(workspace.selection == Workspace.key(for: shell.id) && local.sessions == [shell])
  }

  private func localWorkspace(
    defaults: UserDefaults,
    fixture: WorktreeFixture,
    shell: LocalShell
  ) throws -> LocalWorkspace {
    let root = fixture.root
    try defaults.set(JSONEncoder().encode([shell]), forKey: "local.sessions")
    let probe = root.appending(path: "version-probe")
    try fixture.write(
      "#!/bin/sh\n[ \"$1\" = version ] && printf 'zmx\\t0.8.1\\nsocket_dir\\t%s\\n' \"$HOME\"\n",
      at: probe
    )
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: probe.path)
    let local = LocalWorkspace(
      defaults: defaults, home: root, environment: ["TAMOK_DATA_DIR": root.path, "HOME": root.path],
      zmxCandidates: [probe.path]
    )
    local.preferredBackend = .zmx
    return local
  }

  @Test func hostRowsAndUnavailableFoldersCannotRouteLocalActions() async throws {
    let domain = UUID().uuidString
    let root = FileManager.default.temporaryDirectory.appending(path: domain)
    let defaults = try #require(UserDefaults(suiteName: domain))
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer {
      defaults.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: root)
    }
    let local = LocalWorkspace(defaults: defaults, home: root, zmxCandidates: [])
    let fixture = FixtureMachine(id: "mirror", name: "Fixture")
    let workspace = Workspace(fixtures: [fixture], local: local)
    await workspace.start(restoring: nil)
    workspace.select(HostSessionKey("mirror/review"))
    #expect(workspace.terminalTabShortcut == nil && workspace.readerTabShortcut?.key == "t")
    #expect(!workspace.canRefresh && !workspace.canCreateWorktree && !workspace.canStartTerminal)
    #expect(workspace.existingFolder == nil)
    workspace.newTerminalTab { _, _ in Issue.record("Unexpected terminal launch") }
    workspace.reveal { _ in Issue.record("Unexpected Finder request") }
    workspace.newWorktree { _ in Issue.record("Unexpected worktree sheet") }
    #expect(await fixture.rejectedFrameCount == 0)
    workspace.chooseFolder(root.appending(path: "missing").path)
    #expect(workspace.existingFolder == nil && !workspace.canStartTerminal && !workspace.canCreateWorktree)
    workspace.reveal { _ in Issue.record("Unavailable directory") }
    #expect(local.sessions.isEmpty)
    await workspace.hosts[0].setConnected(false)
  }
}
