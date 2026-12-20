import Foundation
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct LocalPlaceRemovalTests {
  @Test func removingAddedFolderHidesItWithoutDeletingFilesAndReaddingRestoresIt() async throws {
    let suite = "test-remove-added-folder-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let root = URL(filePath: "/private/tmp/remove-folder-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let folderA = root.appending(path: "notes-a")
    let folderB = root.appending(path: "notes-b")
    try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)
    let sentinel = folderA.appending(path: "keep.txt")
    try Data("untouched".utf8).write(to: sentinel)

    let local = LocalWorkspace(defaults: defaults, home: root, zmxCandidates: [])
    let workspace = Workspace(defaults: defaults, local: local)
    local.rememberFolder(folderA.path)
    local.rememberFolder(folderB.path)
    await local.refreshRepositories()
    workspace.chooseFolder(folderA.path)
    local.places.update { $0.togglePin(folderA.path) }
    #expect(local.repos.map(\.id).contains(folderA.path))
    #expect(local.places.order.isPinned(folderA.path))

    // Remove folderA from the sidebar: files on disk stay untouched, selection falls back to folderB.
    await workspace.removePlace(folderA.path)
    #expect(!local.repos.map(\.id).contains(folderA.path))
    #expect(!workspace.sidebarPlaces.contains(folderA.path))
    #expect(!workspace.unlistedFolders.contains(folderA.path))
    #expect(!local.places.order.isPinned(folderA.path))
    #expect(workspace.folderContext == folderB.path)
    #expect(FileManager.default.fileExists(atPath: sentinel.path))
    #expect(try Data(contentsOf: sentinel) == Data("untouched".utf8))

    // Hidden state persists across reload.
    let reloaded = LocalWorkspace(defaults: defaults, home: root, zmxCandidates: [])
    await reloaded.refreshRepositories()
    #expect(!reloaded.repos.map(\.id).contains(folderA.path))
    #expect(reloaded.repos.map(\.id).contains(folderB.path))

    // Re-adding the same folder restores it immediately.
    reloaded.rememberFolder(folderA.path)
    await reloaded.refreshRepositories()
    #expect(reloaded.repos.map(\.id).contains(folderA.path))
  }

  @Test func removingAutoDiscoveredRepoHidesRepoAndWorktreesWithoutTouchingDiskAndRestoresOnReadd() async throws {
    let suite = "test-remove-discovered-repo-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let root = URL(filePath: "/private/tmp/remove-repo-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let development = root.appending(path: "development")
    try FileManager.default.createDirectory(at: development, withIntermediateDirectories: true)

    let repoA = try createGitRepo(at: development.appending(path: "alpha"))
    let worktreeA = root.appending(path: "worktrees/alpha-topic")
    try runGit(in: repoA, ["worktree", "add", "-b", "feat/topic", worktreeA.path])
    let repoB = try createGitRepo(at: development.appending(path: "beta"))
    let sentinel = worktreeA.appending(path: "README.md")
    #expect(FileManager.default.fileExists(atPath: sentinel.path))

    let local = LocalWorkspace(defaults: defaults, home: root, zmxCandidates: [])
    let workspace = Workspace(defaults: defaults, local: local)
    await local.refreshRepositories()
    #expect(local.repos.map(\.id).contains(repoA.path))
    #expect(local.repos.map(\.id).contains(repoB.path))

    workspace.chooseFolder(worktreeA.path)
    local.places.update { $0.togglePin(repoA.path) }

    await workspace.removePlace(repoA.path)
    #expect(!local.repos.map(\.id).contains(repoA.path))
    #expect(!workspace.sidebarPlaces.contains(repoA.path))
    #expect(!workspace.unlistedFolders.contains(worktreeA.path))
    #expect(!local.places.order.isPinned(repoA.path))
    #expect(workspace.folderContext == repoB.path)
    #expect(FileManager.default.fileExists(atPath: repoA.path))
    #expect(FileManager.default.fileExists(atPath: sentinel.path))

    // Auto-discovered repo stays hidden after reload.
    let reloaded = LocalWorkspace(defaults: defaults, home: root, zmxCandidates: [])
    await reloaded.refreshRepositories()
    #expect(!reloaded.repos.map(\.id).contains(repoA.path))
    #expect(reloaded.repos.map(\.id).contains(repoB.path))

    // Removing the last remaining repo clears folderContext cleanly without crashing.
    let reloadedWorkspace = Workspace(defaults: defaults, local: reloaded)
    reloadedWorkspace.chooseFolder(repoB.path)
    await reloadedWorkspace.removePlace(repoB.path)
    #expect(reloaded.repos.isEmpty)
    #expect(reloadedWorkspace.folderContext == nil)

    // Re-adding repoA brings back both the repository and its worktree.
    reloaded.rememberFolder(repoA.path)
    await reloaded.refreshRepositories()
    let restored = try #require(reloaded.repos.first { $0.id == repoA.path })
    #expect(restored.worktrees?.contains { $0.path == worktreeA.path } == true)
  }

  private func createGitRepo(at url: URL) throws -> URL {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    try runGit(in: url, ["init", "-b", "main"])
    try runGit(in: url, ["config", "user.email", "test@example.com"])
    try runGit(in: url, ["config", "user.name", "Test"])
    try Data("hello\n".utf8).write(to: url.appending(path: "README.md"))
    try runGit(in: url, ["add", "README.md"])
    try runGit(in: url, ["commit", "-m", "initial"])
    return URL(filePath: LocalRepositories.resolvedPath(url.path))
  }

  private func runGit(in directory: URL, _ args: [String]) throws {
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/git")
    process.arguments = args
    process.currentDirectoryURL = directory
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0, "git \(args.joined(separator: " ")) failed")
  }
}
