import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct P03ErgonomicsTests {
  @Test func apfsCloneRegularFileCopiesAndRespectsNoOverwrite() throws {
    let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
      .appending(path: "tamok-clone-test-\(UUID().uuidString)", directoryHint: .isDirectory)
    let src = root.appending(path: "src", directoryHint: .isDirectory)
    let dst = root.appending(path: "dst", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: dst, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    try Data("SECRET=1\n".utf8).write(to: src.appending(path: ".env"))
    let srcFD = try #require(LocalWorktreeFileIO.openDirectoryChain(
      rootPath: src.path, components: [], createMissing: false
    ))
    let dstFD = try #require(LocalWorktreeFileIO.openDirectoryChain(
      rootPath: dst.path, components: [], createMissing: false
    ))
    defer { close(srcFD); close(dstFD) }

    let first = LocalWorktreeFileIO.cloneRegularFile(
      srcParentFD: srcFD, srcName: ".env", destParentFD: dstFD, destName: ".env"
    )
    #expect(first == .cloned)
    #expect(try String(contentsOf: dst.appending(path: ".env"), encoding: .utf8) == "SECRET=1\n")

    let second = LocalWorktreeFileIO.cloneRegularFile(
      srcParentFD: srcFD, srcName: ".env", destParentFD: dstFD, destName: ".env"
    )
    #expect(second == .alreadyExists)
  }

  @Test func tamokRepoConfigTrustGateApprovesHashAndInvalidatesOnChange() throws {
    let suite = "tamok.repoConfig.test." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
      .appending(path: suite, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
      defaults.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: root)
    }

    let configFile = root.appending(path: "tamok.json")
    try Data(#"{"setup":"bun install","run":"bun dev","scripts":{"Test":"bun test"}}"#.utf8).write(to: configFile)

    let loaded = try #require(LoadedTamokRepoConfig.load(repoRoot: root.path))
    #expect(loaded.config.setup == "bun install")
    #expect(loaded.config.run == "bun dev")
    #expect(loaded.config.namedScripts.map(\.name) == ["Test"])

    let trust = TamokRepoTrustStore(defaults: defaults)
    #expect(!trust.isTrusted(loaded))
    trust.approve(loaded)
    #expect(trust.isTrusted(loaded))

    // Modifying tamok.json changes its SHA-256 and automatically revokes trust.
    try Data(#"{"setup":"evil","run":"bun dev"}"#.utf8).write(to: configFile)
    let modified = try #require(LoadedTamokRepoConfig.load(repoRoot: root.path))
    #expect(modified.sha256 != loaded.sha256)
    #expect(!trust.isTrusted(modified))
  }

  @Test func undoCloseAndCloseOtherAndRightPreserveHistory() throws {
    let suite = "tamok.undoClose.test." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let root = FileManager.default.temporaryDirectory.appending(path: suite)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
      defaults.removePersistentDomain(forName: suite)
      try? FileManager.default.removeItem(at: root)
    }

    let shells = (0 ..< 4).map { _ in LocalShell(id: UUID(), folder: root.path) }
    try defaults.set(JSONEncoder().encode(shells), forKey: "local.sessions")
    let local = LocalWorkspace(defaults: defaults, home: root, zmxCandidates: [])
    let workspace = Workspace(defaults: defaults, local: local)
    workspace.chooseFolder(root.path)
    for shell in shells {
      workspace.select(Workspace.key(for: shell.id))
    }
    try #require(workspace.layout.focusedSplit.tabs.count == 4)

    let firstPane = workspace.layout.focusedSplit.tabs[0]
    let secondPane = workspace.layout.focusedSplit.tabs[1]
    // Close tabs to the right of index 1 (closes index 2 and 3).
    #expect(workspace.closeTabsToRight(of: secondPane.id) == 2)
    #expect(workspace.layout.focusedSplit.tabs.map(\.id) == [firstPane.id, secondPane.id])
    #expect(workspace.canReopenClosedTab)

    // Reopen restores the most recently closed tab.
    #expect(workspace.reopenClosedTab())
    #expect(workspace.layout.focusedSplit.tabs.count == 3)

    // Close other tabs keeps only the pivot tab.
    #expect(workspace.closeOtherTabs(keeping: firstPane.id) == 2)
    #expect(workspace.layout.focusedSplit.tabs.map(\.id) == [firstPane.id])
    workspace.undoClose.cancelAll()
  }

  @Test func commandPaletteParsesPRNumberFileLineAndRanksByRecency() throws {
    #expect(CommandPaletteQueryParser.pullRequestNumber(from: "#128") == 128)
    #expect(CommandPaletteQueryParser.pullRequestNumber(from: "pr 42") == 42)
    #expect(CommandPaletteQueryParser.pullRequestNumber(from: "hello") == nil)

    let target = try #require(CommandPaletteQueryParser.fileTarget(from: "SplitTabBar.swift:42"))
    #expect(target.queryPath == "SplitTabBar.swift")
    #expect(target.line == 42)

    let suite = "tamok.paletteRecency.test." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let recency = CommandPaletteRecency(defaults: defaults)
    recency.record("b")

    let items = [
      CommandPaletteItem(
        id: "a", kind: .action, title: "Alpha", subtitle: "", systemImage: "star",
        shortcut: nil, keywords: [], perform: {}
      ),
      CommandPaletteItem(
        id: "b", kind: .action, title: "Beta", subtitle: "", systemImage: "star",
        shortcut: nil, keywords: [], perform: {}
      ),
    ]
    let ranked = CommandPaletteMatcher.filter(items, query: "", recencyRanks: recency.rankMap())
    #expect(ranked.map(\.id) == ["b", "a"])
  }

  @Test func worktreeArchiveAndPinningAndBranchCleanupGuards() throws {
    let suite = "tamok.archive.test." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = WorktreeArchiveStore(defaults: defaults)
    let repo = RepoEntry(
      id: "/repo",
      name: "repo",
      kind: .git,
      worktrees: [
        WorktreeEntry(path: "/repo", branch: "main", isMain: true),
        WorktreeEntry(path: "/repo-wt/a", branch: "feat/a", isMain: false),
        WorktreeEntry(path: "/repo-wt/b", branch: "feat/b", isMain: false),
      ]
    )

    store.archive("/repo-wt/a")
    store.togglePin("/repo-wt/b")
    #expect(store.archivedWorktrees(in: repo).map(\.path) == ["/repo-wt/a"])
    #expect(store.orderedActiveWorktrees(from: repo.worktrees ?? []).map(\.path) == ["/repo", "/repo-wt/b"])

    store.unarchive("/repo-wt/a")
    #expect(store.archivedWorktrees(in: repo).isEmpty)
    #expect(store.orderedActiveWorktrees(from: repo.worktrees ?? []).map(\.path) == [
      "/repo", "/repo-wt/b", "/repo-wt/a",
    ])

    #expect(!WorktreeBranchCleanup.canDeleteLocalBranch("main"))
    #expect(!WorktreeBranchCleanup.canDeleteLocalBranch("master"))
    #expect(!WorktreeBranchCleanup.canDeleteLocalBranch("-flag"))
    #expect(WorktreeBranchCleanup.canDeleteLocalBranch("feat/cleanup"))
  }
}
