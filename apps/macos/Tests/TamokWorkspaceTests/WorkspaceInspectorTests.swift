import Foundation
import Observation
import Synchronization
@testable import TamokWorkspace
import Testing

/// Right-side inspector toggling, panel switching, focus/layout preservation, and worktree context (TAM-240).
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct WorkspaceInspectorTests {
  @Test func inspectorTogglesSwitchesAndCollapsesCleanly() {
    let inspector = WorkspaceInspector()
    #expect(inspector.panel == nil)
    #expect(!inspector.isPresented)

    inspector.toggle(.files)
    #expect(inspector.panel == .files)
    #expect(inspector.isPresented)

    inspector.toggle(.pullRequest)
    #expect(inspector.panel == .pullRequest)
    #expect(inspector.isPresented)

    inspector.toggle(.pullRequest)
    #expect(inspector.panel == nil)
    #expect(!inspector.isPresented)

    inspector.show(.files)
    #expect(inspector.panel == .files)
    inspector.hide()
    #expect(inspector.panel == nil)
  }

  @Test func togglingInspectorPreservesTerminalSelectionLayoutAndWindowBody() async throws {
    let domain = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    let root = FileManager.default.temporaryDirectory.appending(path: domain)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer {
      defaults.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: root)
    }

    let shells = (0 ..< 2).map { _ in LocalShell(id: UUID(), folder: root.path) }
    try defaults.set(JSONEncoder().encode(shells), forKey: "local.sessions")
    let workspace = Workspace(local: LocalWorkspace(defaults: defaults, home: root, zmxCandidates: []))
    await workspace.start(restoring: nil)
    workspace.chooseFolder(root.path)
    workspace.select(Workspace.key(for: shells[0].id))
    workspace.split()
    workspace.select(Workspace.key(for: shells[1].id))

    let layoutBefore = workspace.layout
    let selectionBefore = workspace.selection
    let windowInvalidated = Mutex(false)
    withObservationTracking {
      _ = WorkspaceView(workspace: workspace).body
    } onChange: {
      windowInvalidated.withLock { $0 = true }
    }

    workspace.inspector.toggle(.files)
    workspace.inspector.toggle(.pullRequest)
    workspace.inspector.hide()

    #expect(workspace.layout == layoutBefore)
    #expect(workspace.selection == selectionBefore)
    #expect(!windowInvalidated.withLock { $0 }, "toggling the inspector must not invalidate WorkspaceView.body")
  }

  @Test func selectedWorktreeContextResolvesLocalFolderAndGitBranch() async throws {
    let domain = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    let base = FileManager.default.temporaryDirectory.appending(path: domain)
    let repo = base.appending(path: "development/sample")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    defer {
      defaults.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: base)
    }

    #expect(LocalCommand.read("/usr/bin/git", ["-C", repo.path, "init", "-q", "-b", "feat/inspect"]) != nil)
    #expect(LocalCommand.read("/usr/bin/git", ["-C", repo.path, "config", "user.email", "t@example.com"]) != nil)
    #expect(LocalCommand.read("/usr/bin/git", ["-C", repo.path, "config", "user.name", "Test"]) != nil)
    try Data("hi\n".utf8).write(to: repo.appending(path: "README.md"))
    #expect(LocalCommand.read("/usr/bin/git", ["-C", repo.path, "add", "README.md"]) != nil)
    #expect(LocalCommand.read("/usr/bin/git", ["-C", repo.path, "commit", "-q", "-m", "init"]) != nil)

    let local = LocalWorkspace(defaults: defaults, home: base, zmxCandidates: [])
    let workspace = Workspace(local: local)
    await workspace.start(restoring: nil)
    await local.refreshRepositories()
    let resolvedRepo = LocalRepositories.resolvedPath(repo.path)
    workspace.chooseFolder(resolvedRepo)

    let context = try #require(workspace.selectedWorktreeContext)
    #expect(context.folder == resolvedRepo)
    #expect(context.repository == resolvedRepo)
    #expect(context.branch == "feat/inspect")
  }

  @Test func inspectorWidthIsSharedAcrossPanelsClampsToDetailRoomMigratesAndResets() throws {
    let domain = "tamok.inspector.width.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }

    let inspector = WorkspaceInspector(defaults: defaults)
    #expect(inspector.width(for: .changes) == 400)
    #expect(inspector.width(for: .files) == 400)
    #expect(inspector.width(for: .pullRequest) == 400)

    // Resizing one panel preserves that exact width when switching across Changes, Files, and Pull Request.
    inspector.setWidth(640, for: .changes)
    #expect(inspector.width(for: .changes) == 640)
    #expect(inspector.width(for: .files) == 640)
    #expect(inspector.width(for: .pullRequest) == 640)

    // Below-minimum resize clamps cleanly across all panels.
    inspector.setWidth(120, for: .files)
    #expect(inspector.width(for: .files) == WorkspaceInspector.minWidth)
    #expect(inspector.width(for: .changes) == WorkspaceInspector.minWidth)

    // Narrowing the window clamps dynamically without losing the user's preferred wider width.
    inspector.setWidth(640)
    inspector.updateAvailableDetailWidth(700)
    #expect(inspector.width(for: .changes) == 700 - WorkspaceInspector.minReaderWidth)
    #expect(inspector.width(for: .pullRequest) == 700 - WorkspaceInspector.minReaderWidth)
    inspector.updateAvailableDetailWidth(1200)
    #expect(inspector.width(for: .changes) == 640)
    #expect(inspector.width(for: .files) == 640)

    // Persisted shared width survives reload across restarts.
    let reopened = WorkspaceInspector(defaults: defaults)
    #expect(reopened.width(for: .changes) == 640)
    #expect(reopened.width(for: .files) == 640)
    #expect(reopened.width(for: .pullRequest) == 640)

    // Double-click reset restores default width and clears persisted preference.
    reopened.resetWidth()
    #expect(reopened.width(for: .changes) == 400)
    #expect(reopened.width(for: .files) == 400)
    #expect(defaults.object(forKey: WorkspaceInspector.sharedWidthKey) == nil)

    // Legacy per-panel keys migrate cleanly on first launch after upgrade.
    defaults.set(520.0, forKey: WorkspaceInspector.widthKey(for: .changes))
    let migrated = WorkspaceInspector(defaults: defaults)
    #expect(migrated.width(for: .files) == 520)
    #expect(migrated.width(for: .pullRequest) == 520)
    migrated.resetWidth()
    #expect(defaults.object(forKey: WorkspaceInspector.widthKey(for: .changes)) == nil)
  }
}
