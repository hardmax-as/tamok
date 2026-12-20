import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct WorkspaceTopbarAndFilterTests {
  // MARK: - SidebarWorktreeFilter

  @Test func sidebarFilterMatchesAllEightModesIncludingWorkingAndIdle() {
    let inactive = SidebarWorktreeFilterInput(
      hasRunningAgent: false, hasWorkingAgent: false, hasLiveTerminal: false, needsYou: false, pullRequest: nil
    )
    let idleTerminal = SidebarWorktreeFilterInput(
      hasRunningAgent: false, hasWorkingAgent: false, hasLiveTerminal: true, needsYou: false, pullRequest: nil
    )
    let workingAgent = SidebarWorktreeFilterInput(
      hasRunningAgent: true, hasWorkingAgent: true, hasLiveTerminal: true, needsYou: false, pullRequest: nil
    )
    let waitingAgent = SidebarWorktreeFilterInput(
      hasRunningAgent: true, hasWorkingAgent: false, hasLiveTerminal: true, needsYou: true,
      pullRequest: PullRequestBadge(number: 101, state: .open, checks: .passing)
    )
    let draftFailing = SidebarWorktreeFilterInput(
      hasRunningAgent: false, hasWorkingAgent: false, hasLiveTerminal: false, needsYou: false,
      pullRequest: PullRequestBadge(number: 102, state: .draft, checks: .failing)
    )
    let mergedPR = SidebarWorktreeFilterInput(
      hasRunningAgent: false, hasWorkingAgent: false, hasLiveTerminal: false, needsYou: false,
      pullRequest: PullRequestBadge(number: 103, state: .merged, checks: .passing)
    )
    let closedPR = SidebarWorktreeFilterInput(
      hasRunningAgent: false, hasWorkingAgent: false, hasLiveTerminal: false, needsYou: false,
      pullRequest: PullRequestBadge(number: 104, state: .closed)
    )
    let all = [inactive, idleTerminal, workingAgent, waitingAgent, draftFailing, mergedPR, closedPR]

    #expect(all.allSatisfy { $0.matches(.all) })
    #expect(!inactive.matches(.active) && idleTerminal.matches(.active) && workingAgent.matches(.active))
    #expect(workingAgent.matches(.working) && !idleTerminal.matches(.working) && !waitingAgent.matches(.working))
    #expect(idleTerminal.matches(.idle) && !inactive.matches(.idle) && !workingAgent.matches(.idle))
    #expect(!waitingAgent.matches(.idle))
    #expect(waitingAgent.matches(.needsYou) && !idleTerminal.matches(.needsYou))
    #expect(waitingAgent.matches(.openPR) && draftFailing.matches(.openPR) && !mergedPR.matches(.openPR))
    #expect(draftFailing.matches(.failingCI) && !waitingAgent.matches(.failingCI))
    #expect(mergedPR.matches(.merged) && !waitingAgent.matches(.merged) && !closedPR.matches(.merged))

    let counts = SidebarWorktreeFilterCounts(inputs: all)
    #expect(counts.count(for: .all) == 7)
    #expect(counts.count(for: .active) == 3)
    #expect(counts.count(for: .working) == 1)
    #expect(counts.count(for: .idle) == 1)
    #expect(counts.count(for: .needsYou) == 1)
    #expect(counts.count(for: .openPR) == 2)
    #expect(counts.count(for: .failingCI) == 1)
    #expect(counts.count(for: .merged) == 1)
  }

  @Test func workspaceFiltersWorktreesByPRAndLiveActivity() async throws {
    let domain = "tamok.test.sidebar-filter." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    let root = URL(filePath: "/private/tmp/tamok-filter-" + String(UUID().uuidString.prefix(8)))
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
      defaults.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: root)
    }

    let fixture = try WorktreeFixture(root: root)
    let mergedTree = root.appending(path: "trees/merged-branch")
    try fixture.git(["worktree", "add", "-b", "feat/merged", "--", mergedTree.path])

    let shells = [LocalShell(id: UUID(), folder: fixture.sibling.path)]
    try defaults.set(JSONEncoder().encode(shells), forKey: "local.sessions")
    let local = LocalWorkspace(
      defaults: defaults,
      home: root,
      environment: ["HOME": root.path, "PATH": "/usr/bin:/bin", "TAMOK_DATA_DIR": root.path],
      zmxCandidates: [],
      agentDirectories: []
    )
    await local.refreshRepositories()

    let lookup = FixedPRLookup(badges: [
      fixture.main.path: [
        "other": PullRequestBadge(number: 20, state: .open, checks: .failing),
        "feat/merged": PullRequestBadge(number: 19, state: .merged, checks: .passing),
      ],
    ])
    let workspace = Workspace(defaults: defaults, local: local, pullRequests: WorktreePullRequests(lookup: lookup))
    workspace.savedGitHubLookups = true
    await workspace.refreshPullRequests(repositories: [fixture.main.path], activation: true)

    let repo = try #require(local.repos.first { $0.id == fixture.main.path })
    #expect(workspace.filteredWorktrees(in: repo, matching: .all).count == 3)
    #expect(workspace.filteredWorktrees(in: repo, matching: .active).map(\.path) == [fixture.sibling.path])
    #expect(workspace.filteredWorktrees(in: repo, matching: .openPR).map(\.path) == [fixture.sibling.path])
    #expect(workspace.filteredWorktrees(in: repo, matching: .failingCI).map(\.path) == [fixture.sibling.path])
    #expect(workspace.filteredWorktrees(in: repo, matching: .merged).map(\.path) == [mergedTree.path])
    #expect(workspace.filteredWorktrees(in: repo, matching: .needsYou).isEmpty)

    let counts = workspace.sidebarFilterCounts(in: local)
    #expect(counts.count(for: .all) == 3)
    #expect(counts.count(for: .active) == 1)
    #expect(counts.count(for: .failingCI) == 1)
    #expect(counts.count(for: .merged) == 1)
  }

  // MARK: - ToolbarCustomizationSettings

  @Test func toolbarCustomizationPersistsAllTogglesAndPerAgentVisibility() throws {
    let domain = "tamok.test.toolbar-settings." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }

    let settings = ToolbarCustomizationSettings(defaults: defaults)
    #expect(
      settings.showRepoStats && settings.showQuickAgentLaunchers
        && settings.showSidebarWorktreeFilter && settings.showBroadcastButton
    )
    #expect(settings.isDefault)
    for kind in QuickAgentKind.allCases {
      #expect(settings.isAgentVisible(kind))
    }

    settings.showRepoStats = false
    settings.showQuickAgentLaunchers = false
    settings.showSidebarWorktreeFilter = false
    settings.showBroadcastButton = false
    settings.setAgentVisible(.opencode, visible: false)
    settings.setAgentVisible(.gemini, visible: false)
    #expect(!settings.isDefault)

    let reloaded = ToolbarCustomizationSettings(defaults: defaults)
    #expect(
      !reloaded.showRepoStats && !reloaded.showQuickAgentLaunchers
        && !reloaded.showSidebarWorktreeFilter && !reloaded.showBroadcastButton
    )
    #expect(!reloaded.isAgentVisible(.opencode) && !reloaded.isAgentVisible(.gemini))
    #expect(reloaded.isAgentVisible(.claude) && reloaded.isAgentVisible(.codex))

    reloaded.resetDefaults()
    #expect(reloaded.isDefault)
    #expect(ToolbarCustomizationSettings(defaults: defaults).isDefault)
  }

  @Test func repoStatsPopoverTabOrderMatchesToolbarButtonsLeftToRight() {
    #expect(RepoStatsTab.allCases == [.issues, .pullRequests, .commits])
    #expect(RepoStatsTab.allCases.map(\.title) == ["Open Issues", "Open PRs", "Commits"])
  }

  // MARK: - QuickAgentLaunchers

  @Test func quickAgentDiscoveryEscapingAndVisibilityFiltering() async throws {
    let domain = "tamok.test.quick-agent-discovery." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    let root = URL(filePath: "/private/tmp/tamok-agents-disc-" + String(UUID().uuidString.prefix(8)))
    let binDir = root.appending(path: "bin's dir")
    try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
    defer {
      defaults.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: root)
    }

    try writeExecutable("#!/bin/sh\nexit 0\n", to: binDir.appending(path: "claude"), mode: 0o755)
    try writeExecutable("#!/bin/sh\nexit 0\n", to: binDir.appending(path: "agy"), mode: 0o755)
    try writeExecutable("#!/bin/sh\nexit 0\n", to: binDir.appending(path: "codex"), mode: 0o644)

    let catalog = QuickAgentCatalog()
    await catalog.load(directories: [binDir.path])
    #expect(catalog.installed.map(\.kind) == [.claude, .gemini])

    let settings = ToolbarCustomizationSettings(defaults: defaults)
    settings.setAgentVisible(.gemini, visible: false)
    #expect(catalog.visiblePrograms(settings: settings).map(\.kind) == [.claude])

    let agy = try #require(catalog.installed.first { $0.kind == .gemini })
    let script = try #require(QuickAgentProgram.execScript(for: agy.executable))
    #expect(script.hasPrefix("exec '") && script.contains("'\\''"))
    #expect(QuickAgentProgram.execScript(for: "relative/agy") == nil)
    #expect(QuickAgentProgram.execScript(for: "/bad\u{0}path") == nil)
  }

  @Test func quickAgentLauncherRefusesWithoutBackendOrFolder() throws {
    let domain = "tamok.test.quick-agent-refuse." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    let root = URL(filePath: "/private/tmp/tamok-agents-refuse-" + String(UUID().uuidString.prefix(8)))
    let binDir = root.appending(path: "bin")
    try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
    defer {
      defaults.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: root)
    }

    try writeExecutable("#!/bin/sh\nexit 0\n", to: binDir.appending(path: "claude"), mode: 0o755)
    let claude = try #require(QuickAgentProgram(.claude, directories: [binDir.path]))

    var launches = 0
    let launcher = QuickAgentLauncher(
      startAgent: { _, _, _, _ in launches += 1; return true },
      startScript: { _, _, _ in launches += 1; return true }
    )
    let local = LocalWorkspace(
      defaults: defaults, home: root, environment: ["HOME": root.path, "PATH": "/usr/bin:/bin"],
      zmxCandidates: [], agentDirectories: [binDir.path]
    )
    let workspace = Workspace(defaults: defaults, local: local)
    #expect(!launcher.canLaunch(in: workspace))
    if case .unavailable = launcher.launch(claude, in: workspace) {} else {
      Issue.record("Expected unavailable when backend is missing")
    }
    #expect(launches == 0)
  }

  @Test func quickAgentLauncherDispatchesAgentAndScriptWhenReady() async throws {
    let domain = "tamok.test.quick-agent-launch." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    let root = URL(filePath: "/private/tmp/tamok-agents-launch-" + String(UUID().uuidString.prefix(8)))
    let binDir = root.appending(path: "bin")
    let workDir = root.appending(path: "project")
    try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    defer {
      defaults.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: root)
    }

    try writeExecutable("#!/bin/sh\nexit 0\n", to: binDir.appending(path: "claude"), mode: 0o755)
    try writeExecutable("#!/bin/sh\nexit 0\n", to: binDir.appending(path: "agy"), mode: 0o755)
    let keeperPath = binDir.appending(path: "tamok-keeper")
    let rostaPath = binDir.appending(path: "rosta")
    try writeExecutable("#!/bin/sh\nexit 0\n", to: keeperPath, mode: 0o755)
    try writeExecutable("#!/bin/sh\nexit 0\n", to: rostaPath, mode: 0o755)

    let claude = try #require(QuickAgentProgram(.claude, directories: [binDir.path]))
    let agy = try #require(QuickAgentProgram(.gemini, directories: [binDir.path]))
    let agyScript = try #require(QuickAgentProgram.execScript(for: agy.executable))

    var launches = 0
    let launcher = QuickAgentLauncher(
      startAgent: { _, _, _, _ in launches += 1; return true },
      startScript: { _, _, _ in launches += 1; return true }
    )
    let local = LocalWorkspace(
      defaults: defaults, home: root,
      environment: [
        "HOME": root.path, "PATH": "/usr/bin:/bin", "TAMOK_DATA_DIR": root.path,
        "TAMOK_KEEPER_EXECUTABLE": keeperPath.path, "TAMOK_ROSTA_EXECUTABLE": rostaPath.path,
      ],
      zmxCandidates: [], agentDirectories: [binDir.path], bundledHost: nil
    )
    await local.refresh()
    let workspace = Workspace(defaults: defaults, local: local)
    workspace.chooseFolder(workDir.path)

    #expect(launcher.canLaunch(in: workspace))
    #expect(launcher.launch(claude, in: workspace) == .launchedAgent(.claude, folder: workDir.path))
    #expect(launcher.launch(agy, in: workspace) == .launchedScript(
      .gemini,
      script: agyScript,
      folder: workDir.path
    ))
    #expect(launches == 2)
    #expect(
      QuickAgentLauncher.tooltip(for: .claude, folder: workDir.path, canStartBackend: true)
        == "New Claude Code terminal in project (⌥⌘1)"
    )
  }

  private func writeExecutable(_ content: String, to url: URL, mode: Int) throws {
    try Data(content.utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
  }
}

extension WorkspaceTopbarAndFilterTests {
  @Test func workingAndNeedsYouAgentMarksTrackLoopbackHostState() async throws {
    let domain = "tamok.test.working-marks." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    let root = URL(filePath: "/private/tmp/tamok-working-" + String(UUID().uuidString.prefix(8)))
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
      defaults.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: root)
    }

    let local = LocalWorkspace(
      defaults: defaults,
      home: root,
      environment: ["HOME": root.path, "PATH": "/usr/bin:/bin", "TAMOK_DATA_DIR": root.path],
      zmxCandidates: [],
      agentDirectories: []
    )
    let machine = FixtureMachine(id: "local-mac", name: "Local Mac")
    let endpoint = try HostEndpoint(userInput: "http://127.0.0.1:7680")
    let workspace = Workspace(
      makeTransport: { _, _ in machine.makeTransport() },
      records: SingleHostRecordStore(endpoint: endpoint),
      defaults: defaults,
      local: local
    )
    await workspace.start(restoring: nil)
    let host = try #require(workspace.hosts.first)
    for _ in 0 ..< 50 where !host.store.connection.isLive {
      try await Task.sleep(for: .milliseconds(20))
    }
    try #require(host.store.connection.isLive)

    host.store.apply(.snapshot(seq: 99, sessions: Self.sampleActivitySessions(in: root.path)))

    #expect(workspace.workingAgentMarks(in: root.path) == [.claude])
    #expect(workspace.needsYouAgentMarks(in: root.path) == [.codex])
    #expect(workspace.checkoutHasWorkingAgent(root.path))
    #expect(workspace.checkoutNeedsYou(root.path))

    let row = WorktreeRow(path: root.path, branch: "main", isDefault: true, title: "main")
    let status = workspace.rowStatus(row)
    #expect(status.workingAgents == [.claude])
    #expect(status.needsYouAgents == [.codex])
    #expect(status.accessibilityLabel(for: row).contains("Claude working"))
    #expect(status.accessibilityLabel(for: row).contains("Codex needs you"))
    await host.setConnected(false)
  }

  private static func sampleActivitySessions(in cwd: String) -> [SessionSummary] {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    return [
      SessionSummary(
        id: "zmx_s1", title: "Claude job", agent: "claude", source: "zmx",
        cwd: cwd, state: .working, statusSource: .hook, updatedAt: now
      ),
      SessionSummary(
        id: "zmx_s2", title: "Codex review", agent: "codex", source: "zmx",
        cwd: cwd, state: .needsYou(reason: .input), statusSource: .hook, updatedAt: now
      ),
      SessionSummary(
        id: "zmx_s3", title: "Gemini idle", agent: "gemini", source: "zmx",
        cwd: cwd, state: .idle, statusSource: .hook, updatedAt: now
      ),
    ]
  }
}

private struct SingleHostRecordStore: WorkspaceRecordStoring {
  let endpoint: HostEndpoint

  func load() throws -> [SavedWorkspaceHost] {
    let record = HostRecord(
      id: "local-mac", endpoint: endpoint, deviceId: "dev-local",
      token: "token", hostName: "Local Mac", pairedAt: Date()
    )
    return [SavedWorkspaceHost(id: "local-mac", endpoint: endpoint, record: record)]
  }

  func save(_: HostRecord) throws {}
  func delete(id _: String) throws {}
}

private nonisolated struct FixedPRLookup: PullRequestLookup {
  let badges: [String: [String: PullRequestBadge]]

  func pullRequests(repository: String) async -> [String: PullRequestBadge]? {
    badges[repository]
  }
}
