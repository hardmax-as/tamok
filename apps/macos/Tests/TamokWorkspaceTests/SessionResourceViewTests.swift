import Foundation
import Observation
import Synchronization
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// CPU and memory per terminal in Workspace (TAM-137).
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct SessionResourceViewTests {
  private static let posix = Locale(identifier: "en_US_POSIX")
  private static let busy = SessionResourceUsage(
    cpuPercent: 187.4, memoryBytes: 1_288_490_188, processes: 14, unreadable: 1
  )

  @Test func figuresReadLikeActivityMonitor() {
    #expect(ResourceText.cpu(12.4) == "12%")
    #expect(ResourceText.memory(840 * 1_048_576, locale: Self.posix) == "840 MB")
    #expect(ResourceText.memory(4_404_019, locale: Self.posix) == "4.2 MB")
    #expect(ResourceText.memory(1_288_490_188, locale: Self.posix) == "1.2 GB")
    #expect(ResourceText.memory(12 << 30, locale: Self.posix) == "12 GB")
    #expect(ResourceText.summary(Self.busy, locale: Self.posix) == "CPU 187% · Memory 1.2 GB · 14 processes")
    let first = SessionResourceUsage(cpuPercent: nil, memoryBytes: 9_437_184, processes: 1, unreadable: 0)
    #expect(ResourceText.detail(first, locale: Self.posix) == "– · 9.0 MB")
    #expect(ResourceText.summary(first, locale: Self.posix) == "CPU – · Memory 9.0 MB · 1 process")
    #expect(ResourceText.detail(Self.busy, locale: Self.posix) == "187% · 1.2 GB")
  }

  /// A local tab's figures come from the host on this Mac, under the zmx session the host lists for it.
  @Test func localTabReadsTheLoopbackHostsEntryForItsZmxSession() async throws {
    let fixture = try await LoopbackFixture()
    defer { fixture.remove() }
    let (workspace, shell) = (fixture.workspace, fixture.shell)
    let host = try #require(workspace.localHosts.first)
    let key = Workspace.key(for: shell.id)
    #expect(workspace.resourceEntry(for: key) == nil)
    let id = "zmx:\(shell.name)~\(UUID().uuidString)"
    host.store.apply(.sessionUpdated(seq: 2, session: SessionSummary(
      id: id, title: "shell", agent: "terminal", source: "zmx", cwd: shell.folder, state: .idle,
      statusSource: .programStatus, updatedAt: Date(), preview: nil
    )))
    host.store.apply(.sessionResources(SessionResources(asOf: Date(), sessions: [id: Self.busy])))
    #expect(workspace.resourceEntry(for: key)?.usage == Self.busy)
    #expect(workspace.resourceSummary(for: key)?.hasPrefix("CPU 187%") == true)
  }

  /// A sample reaches the small views that show it, not the tab bar or the sidebar list around them.
  @Test func aSampleLeavesTheTabBarAndSidebarBodiesAlone() async throws {
    let fixture = try await LoopbackFixture()
    defer { fixture.remove() }
    let (workspace, shell) = (fixture.workspace, fixture.shell)
    let host = try #require(workspace.localHosts.first)
    let id = "zmx:\(shell.name)~\(UUID().uuidString)"
    host.store.apply(.sessionUpdated(seq: 2, session: SessionSummary(
      id: id, title: "shell", agent: "terminal", source: "zmx", cwd: shell.folder, state: .idle,
      statusSource: .programStatus, updatedAt: Date(), preview: nil
    )))
    workspace.select(Workspace.key(for: shell.id))
    let split = try #require(workspace.layout.splits.first)
    let pane = try #require(split.tabs.first)
    // The tab's own content, which the bar's ForEach builds only while it renders.
    let bar = Invalidation {
      let tabBar = SplitTabBar(workspace: workspace, split: split, focused: true)
      _ = tabBar.body
      _ = tabBar.tab(pane, number: 1)
    }
    let rows = Invalidation { _ = SessionSidebarRows(workspace: workspace, mode: .folder).body }
    let label = Invalidation { _ = TabCPU(workspace: workspace, key: Workspace.key(for: shell.id)).body }
    host.store.apply(.sessionResources(SessionResources(asOf: Date(), sessions: [id: Self.busy])))
    #expect(label.fired)
    #expect(!bar.fired, "a sample runs the tab bar's body again")
    #expect(!rows.fired, "a sample groups the sidebar's sessions again")
  }

  /// The tab's tooltip follows its session's figures through the button's own watch.
  @Test func tabTooltipFollowsTheSample() async throws {
    let store = HostStore()
    let entry = store.resources.entry(for: "s")
    let button = TabTitle.TitleButton()
    defer { button.stopWatchingUsage() }
    let key = HostSessionKey(hostId: "h", sessionId: "s")
    button.showTooltip("Build · Studio", usageKey: key) { entry.usage.map { ResourceText.summary($0) } }
    #expect(button.toolTip == "Build · Studio")
    store.apply(.sessionResources(SessionResources(asOf: Date(), sessions: ["s": Self.busy])))
    let deadline = ContinuousClock.now + Readiness.deadline
    while button.toolTip?.contains("CPU 187%") != true, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(button.toolTip?.hasPrefix("Build · Studio\nCPU 187%") == true)
  }

  @Test func optInTabMetricsAndMemoryBadgeSettingsDefaultOffAndPersist() throws {
    let suite = "tamok.ram.test.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let settings = WorkspaceStatusBarSettings(defaults: defaults)
    #expect(!settings.showSidebarMemory && !settings.showTabMemory && settings.isDefault)
    settings.showSidebarMemory = true
    settings.showTabMemory = true
    #expect(!settings.isDefault)

    let reloaded = WorkspaceStatusBarSettings(defaults: defaults)
    #expect(reloaded.showSidebarMemory && reloaded.showTabMemory)
    reloaded.resetDefaults()
    #expect(!reloaded.showSidebarMemory && !reloaded.showTabMemory && reloaded.isDefault)

    let idle = SessionResourceUsage(cpuPercent: 1.5, memoryBytes: 512 * 1_048_576, processes: 2, unreadable: 0)
    #expect(ResourceText.tabMetrics(idle, showMemory: false, locale: Self.posix) == nil)
    #expect(ResourceText.tabMetrics(idle, showMemory: true, locale: Self.posix) == "512 MB")
    #expect(ResourceText.tabMetrics(Self.busy, showMemory: false, locale: Self.posix) == "187%")
    #expect(ResourceText.tabMetrics(Self.busy, showMemory: true, locale: Self.posix) == "187% · 1.2 GB")
  }

  @Test func sidebarMemorySumsRepoPathsDeduplicatesAndStaysIsolated() async throws {
    let fixture = try await LoopbackFixture()
    defer { fixture.remove() }
    let (workspace, shell) = (fixture.workspace, fixture.shell)
    let host = try #require(workspace.localHosts.first)
    let worktreePath = shell.folder + "/wt-feature"
    let otherPath = shell.folder + "-other"

    let s1 = "zmx:\(shell.name)~\(UUID().uuidString)"
    let s2 = "keeper:r-feature-1"
    let sOther = "keeper:r-other-1"
    host.store.apply(.snapshot(seq: 3, sessions: [
      SessionSummary(
        id: s1, title: "main", agent: "claude", source: "zmx", cwd: shell.folder, state: .idle,
        statusSource: .programStatus, updatedAt: Date()
      ),
      SessionSummary(
        id: s2, title: "feature", agent: "codex", source: "keeper", cwd: worktreePath, state: .working,
        statusSource: .programStatus, updatedAt: Date()
      ),
      SessionSummary(
        id: sOther, title: "other", agent: "gemini", source: "keeper", cwd: otherPath, state: .idle,
        statusSource: .programStatus, updatedAt: Date()
      ),
    ]))
    let u1 = SessionResourceUsage(cpuPercent: 2, memoryBytes: 300 * 1_048_576, processes: 2, unreadable: 0)
    let u2 = SessionResourceUsage(cpuPercent: 5, memoryBytes: 700 * 1_048_576, processes: 3, unreadable: 0)
    let uOther = SessionResourceUsage(cpuPercent: 1, memoryBytes: 900 * 1_048_576, processes: 1, unreadable: 0)
    host.store.apply(.sessionResources(SessionResources(asOf: Date(), sessions: [s1: u1, s2: u2, sOther: uOther])))

    let single = try #require(workspace.memoryTotals(in: [shell.folder]))
    #expect(single.bytes == 300 * 1_048_576 && single.sessions == 1)

    let repoTotal = try #require(workspace.memoryTotals(in: [shell.folder, worktreePath]))
    #expect(repoTotal.bytes == 1000 * 1_048_576 && repoTotal.sessions == 2)

    let settings = WorkspaceStatusBarSettings.shared(for: workspace.defaults ?? .standard)
    settings.showSidebarMemory = false
    let badgeOff = Invalidation {
      _ = SidebarMemoryBadge(workspace: workspace, paths: [shell.folder, worktreePath], settings: settings).body
    }
    let u1Mid = SessionResourceUsage(cpuPercent: 3, memoryBytes: 400 * 1_048_576, processes: 2, unreadable: 0)
    host.store.apply(.sessionResources(SessionResources(asOf: Date(), sessions: [s1: u1Mid, s2: u2])))
    #expect(!badgeOff.fired, "opt-in memory badge must not observe resource samples while disabled")

    settings.showSidebarMemory = true
    let badgeOn = Invalidation {
      _ = SidebarMemoryBadge(workspace: workspace, paths: [shell.folder, worktreePath], settings: settings).body
    }
    let u1Next = SessionResourceUsage(cpuPercent: 4, memoryBytes: 450 * 1_048_576, processes: 2, unreadable: 0)
    host.store.apply(.sessionResources(SessionResources(asOf: Date(), sessions: [s1: u1Next, s2: u2])))
    #expect(badgeOn.fired)
  }
}

/// Workspace with one local terminal and a live paired host on 127.0.0.1, the host on this Mac.
@MainActor
private struct LoopbackFixture {
  let workspace: Workspace
  let shell: LocalShell
  private let defaults: UserDefaults
  private let domain = UUID().uuidString
  private let root: URL

  init() async throws {
    defaults = try #require(UserDefaults(suiteName: domain))
    root = FileManager.default.temporaryDirectory.appending(path: domain)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    shell = LocalShell(id: UUID(), folder: root.path)
    try defaults.set(JSONEncoder().encode([shell]), forKey: "local.sessions")
    let server = SettingsServer(lookups: nil, undecided: false)
    workspace = try Workspace(
      makeTransport: { _, _ in SettingsTransport(server: server) },
      records: OneRecord(endpoint: HostEndpoint(userInput: "http://127.0.0.1:47800")),
      local: LocalWorkspace(defaults: defaults, home: root, zmxCandidates: [])
    )
    await workspace.start(restoring: nil)
    workspace.chooseFolder(root.path)
    let deadline = ContinuousClock.now + Readiness.deadline
    while workspace.localHosts.isEmpty, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(!workspace.localHosts.isEmpty)
  }

  func remove() {
    defaults.removePersistentDomain(forName: domain)
    try? FileManager.default.removeItem(at: root)
  }
}

/// Records whether anything read in `read` changed afterwards.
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
