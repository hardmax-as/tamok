import Foundation
import TamokProtocol
@testable import TamokWorkspace
import Testing

private actor CountingPullRequestLookup: PullRequestLookup {
  private var requestedRepositories: [String] = []
  private let badgesByRepository: [String: [String: PullRequestBadge]]

  init(badgesByRepository: [String: [String: PullRequestBadge]]) {
    self.badgesByRepository = badgesByRepository
  }

  var requested: [String] {
    requestedRepositories
  }

  func pullRequests(repository: String) async -> [String: PullRequestBadge]? {
    requestedRepositories.append(repository)
    return badgesByRepository[repository] ?? [:]
  }
}

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct RepositorySettingsTests {
  private func makeDefaults() throws -> (UserDefaults, String) {
    let domain = "tamok.test.settings." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    return (defaults, domain)
  }

  @Test func defaultsAreSafeAndNonDestructive() throws {
    let (defaults, domain) = try makeDefaults()
    defer { defaults.removePersistentDomain(forName: domain) }

    let store = WorkspaceRepositorySettingsStore(defaults: defaults)
    let resolved = store.resolved(for: "/private/tmp/nonexistent-repo")
    #expect(resolved.baseBranch == nil)
    #expect(!resolved.copyIgnoredFiles)
    #expect(!resolved.copyUntrackedFiles)
    #expect(resolved.defaultDirectory == nil)
    #expect(resolved.gitForge == .automatic)
    #expect(resolved.mergeStrategy == .merge)
    #expect(resolved.postMergeAction == .doNothing)
  }

  @Test func mergesGlobalDefaultsAndPerRepositoryOverridesWithPersistence() throws {
    let (defaults, domain) = try makeDefaults()
    defer { defaults.removePersistentDomain(forName: domain) }

    let repoA = "/private/tmp/repo-a"
    let repoB = "/private/tmp/repo-b"
    let store = WorkspaceRepositorySettingsStore(defaults: defaults)
    store.updateGlobal {
      $0.copyIgnoredFiles = true
      $0.defaultWorktreeParentDirectory = "/private/tmp/global-trees"
      $0.gitForge = .github
      $0.mergeStrategy = .squash
      $0.postMergeAction = .markForCleanup
    }
    store.updateOverride(for: repoA) {
      $0.baseBranch = "origin/main"
      $0.copyIgnoredFiles = false
      $0.copyUntrackedFiles = true
      $0.defaultDirectory = "/private/tmp/repo-a-trees"
      $0.gitForge = .off
      $0.mergeStrategy = .rebase
      $0.postMergeAction = .doNothing
    }

    let reloaded = WorkspaceRepositorySettingsStore(defaults: defaults)
    let resolvedA = reloaded.resolved(for: repoA)
    #expect(resolvedA.baseBranch == "origin/main")
    #expect(!resolvedA.copyIgnoredFiles)
    #expect(resolvedA.copyUntrackedFiles)
    #expect(resolvedA.defaultDirectory == "/private/tmp/repo-a-trees")
    #expect(resolvedA.gitForge == .off)
    #expect(resolvedA.mergeStrategy == .rebase)
    #expect(resolvedA.postMergeAction == .doNothing)
    #expect(!reloaded.allowsGitHubLookups(for: repoA))

    let resolvedB = reloaded.resolved(for: repoB)
    #expect(resolvedB.baseBranch == nil)
    #expect(resolvedB.copyIgnoredFiles)
    #expect(!resolvedB.copyUntrackedFiles)
    #expect(resolvedB.defaultDirectory == "/private/tmp/global-trees")
    #expect(resolvedB.gitForge == .github)
    #expect(resolvedB.mergeStrategy == .squash)
    #expect(resolvedB.postMergeAction == .markForCleanup)
    #expect(reloaded.allowsGitHubLookups(for: repoB))

    reloaded.resetOverride(for: repoA)
    #expect(reloaded.resolved(for: repoA).gitForge == .github)
    #expect(reloaded.resolved(for: repoA).copyIgnoredFiles)
  }

  @Test func validatesDirectoryPathsAndRejectsRelativeOrEmptyPaths() {
    #expect(RepositorySettingsValidation.sanitizeDirectoryPath(nil) == nil)
    #expect(RepositorySettingsValidation.sanitizeDirectoryPath("   ") == nil)
    #expect(RepositorySettingsValidation.sanitizeDirectoryPath("relative/path") == nil)
    #expect(RepositorySettingsValidation.sanitizeDirectoryPath("/tmp/bad\0path") == nil)
    #expect(RepositorySettingsValidation.sanitizeDirectoryPath("  /private/tmp/trees/  ") == "/private/tmp/trees")
    let tildeExpanded = RepositorySettingsValidation.sanitizeDirectoryPath("~/worktrees")
    #expect(tildeExpanded?.hasPrefix("/") == true)
    #expect(tildeExpanded?.hasSuffix("/worktrees") == true)
  }

  @Test func injectsTamokWorktreeAndRootPathEnvironmentVariables() async throws {
    let (defaults, domain) = try makeDefaults()
    defer { defaults.removePersistentDomain(forName: domain) }

    let root = URL(filePath: "/private/tmp/tamok-env-" + String(UUID().uuidString.prefix(8)))
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let fixture = try WorktreeFixture(root: root)
    let plainFolder = root.appending(path: "plain-folder")
    try FileManager.default.createDirectory(at: plainFolder, withIntermediateDirectories: true)

    let local = LocalWorkspace(
      defaults: defaults,
      home: root,
      environment: ["HOME": root.path, "PATH": "/usr/bin:/bin", "TAMOK_DATA_DIR": root.path]
    )
    local.rememberFolder(plainFolder.path)
    await local.refreshRepositories()

    var worktreeEnv: [String: String] = [:]
    local.applyTerminalEnvironment(&worktreeEnv, for: fixture.sibling.path)
    #expect(worktreeEnv["TAMOK_WORKTREE_PATH"] == fixture.sibling.path)
    #expect(worktreeEnv["TAMOK_ROOT_PATH"] == fixture.main.path)

    var mainEnv: [String: String] = [:]
    local.applyTerminalEnvironment(&mainEnv, for: fixture.main.path)
    #expect(mainEnv["TAMOK_WORKTREE_PATH"] == fixture.main.path)
    #expect(mainEnv["TAMOK_ROOT_PATH"] == fixture.main.path)

    var plainEnv: [String: String] = [:]
    local.applyTerminalEnvironment(&plainEnv, for: plainFolder.path)
    #expect(plainEnv["TAMOK_WORKTREE_PATH"] == plainFolder.path)
    #expect(plainEnv["TAMOK_ROOT_PATH"] == plainFolder.path)
  }

  @Test func gitForgeOffSkipsPullRequestLookupsAndHidesBadgesForThatRepo() async throws {
    let (defaults, domain) = try makeDefaults()
    defer { defaults.removePersistentDomain(forName: domain) }

    let root = URL(filePath: "/private/tmp/tamok-forge-" + String(UUID().uuidString.prefix(8)))
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data(#"{"port":0,"githubLookups":true}"#.utf8).write(to: root.appending(path: "config.json"))

    let repoEnabled = "/private/tmp/repo-enabled"
    let repoDisabled = "/private/tmp/repo-disabled"
    let badgeEnabled = PullRequestBadge(number: 101, state: .open, checks: .passing, url: nil, title: "Enabled PR")
    let badgeDisabled = PullRequestBadge(number: 202, state: .open, checks: .passing, url: nil, title: "Disabled PR")
    let lookup = CountingPullRequestLookup(badgesByRepository: [
      repoEnabled: ["feat/one": badgeEnabled],
      repoDisabled: ["feat/two": badgeDisabled],
    ])

    let local = LocalWorkspace(
      defaults: defaults,
      home: root,
      environment: ["HOME": root.path, "PATH": "/usr/bin:/bin", "TAMOK_DATA_DIR": root.path]
    )
    local.repositorySettings.updateOverride(for: repoDisabled) { $0.gitForge = .off }

    let workspace = Workspace(defaults: defaults, local: local, pullRequests: WorktreePullRequests(lookup: lookup))
    await workspace.refreshPullRequests(activation: true)
    await workspace.refreshPullRequests(repositories: [repoEnabled, repoDisabled], activation: true)

    #expect(await lookup.requested == [repoEnabled])
    let rowEnabled = WorktreeRow(path: repoEnabled + "/wt", branch: "feat/one", isDefault: false, title: "feat/one")
    let rowDisabled = WorktreeRow(path: repoDisabled + "/wt", branch: "feat/two", isDefault: false, title: "feat/two")
    #expect(workspace.pullRequest(for: rowEnabled, repository: repoEnabled) == badgeEnabled)
    #expect(workspace.pullRequest(for: rowDisabled, repository: repoDisabled) == nil)

    // Turning off the previously enabled repo immediately hides its badge and clears it on refresh.
    local.repositorySettings.updateOverride(for: repoEnabled) { $0.gitForge = .off }
    #expect(workspace.pullRequest(for: rowEnabled, repository: repoEnabled) == nil)
    await workspace.refreshPullRequests(repositories: [repoEnabled, repoDisabled], activation: true)
    #expect(workspace.pullRequests.badges[repoEnabled] == nil)
  }
}
