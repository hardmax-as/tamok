import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct UnvisitedTabTitleTests {
  @Test func persistsObservedTitleAcrossReloadWithoutClobberingGenericFallback() throws {
    let domain = "test-persisted-title-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }

    let folder = "/tmp/mba"
    let shell = LocalShell(id: UUID(), folder: folder)
    try defaults.set(JSONEncoder().encode([shell]), forKey: "local.sessions")

    let first = LocalWorkspace(defaults: defaults, zmxCandidates: [])
    #expect(first.title(for: shell) == "mba")
    first.recordObservedTitle("Krav til Oindustry-rapporten", for: shell.id)

    let reloaded = LocalWorkspace(defaults: defaults, zmxCandidates: [])
    let restored = try #require(reloaded.sessions.first(where: { $0.id == shell.id }))
    #expect(restored.lastObservedTitle == "Krav til Oindustry-rapporten")
    #expect(reloaded.title(for: restored) == "Krav til Oindustry-rapporten")
    #expect(reloaded.searchTabTitles(in: folder).contains("Krav til Oindustry-rapporten"))

    reloaded.conversationTitles[shell.id] = "Claude"
    #expect(reloaded.title(for: restored) == "Krav til Oindustry-rapporten")

    reloaded.conversationTitles[shell.id] = "New topic"
    #expect(reloaded.title(for: restored) == "New topic")
    reloaded.rename(shell.id, to: "Pinned tab")
    let renamed = try #require(reloaded.sessions.first(where: { $0.id == shell.id }))
    #expect(reloaded.title(for: renamed) == "Pinned tab")

    reloaded.recordObservedTitle(nil, for: shell.id)
    let cleared = try #require(reloaded.sessions.first(where: { $0.id == shell.id }))
    #expect(cleared.lastObservedTitle == nil)
  }

  @Test func unvisitedLocalTabResolvesLoopbackHostTitleBeforeAttachment() async throws {
    let domain = "test-loopback-tab-title-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }

    let folder = "/tmp/mba"
    let shellA = LocalShell(id: UUID(), folder: folder, agent: .claude, backend: .rosta)
    var shellB = LocalShell(id: UUID(), folder: folder, agent: .claude, backend: .rosta)
    shellB.lastObservedTitle = "Amathuba-frister og kalender"
    try defaults.set(JSONEncoder().encode([shellA, shellB]), forKey: "local.sessions")

    let server = SettingsServer(lookups: nil, undecided: false)
    let local = LocalWorkspace(defaults: defaults, zmxCandidates: [])
    let workspace = try Workspace(
      makeTransport: { _, _ in SettingsTransport(server: server) },
      records: OneRecord(endpoint: HostEndpoint(userInput: "http://127.0.0.1:47800")),
      local: local
    )
    await workspace.start(restoring: nil)
    let host = try await waitForLocalHost(in: workspace)

    host.store.apply(.sessionUpdated(
      seq: 2,
      session: makeKeeperSession(name: shellA.name, title: "Krav til Oindustry-rapporten", cwd: folder)
    ))
    host.store.apply(.sessionUpdated(
      seq: 3,
      session: makeKeeperSession(name: shellB.name, title: "mba", cwd: folder)
    ))

    let paneA = WorkspaceLayout.Pane(key: Workspace.key(for: shellA.id))
    let paneB = WorkspaceLayout.Pane(key: Workspace.key(for: shellB.id))
    #expect(workspace.tabTitle(for: paneA) == "Krav til Oindustry-rapporten")
    #expect(workspace.tabTitle(for: paneB) == "Amathuba-frister og kalender")
  }

  @Test func backgroundProbePopulatesUnmountedTabTitleAndPersistsItBeforeClick() throws {
    let domain = "test-bg-probe-title-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }

    let folder = "/tmp/mba"
    let unvisited = LocalShell(id: UUID(), folder: folder, agent: .claude, backend: .rosta)
    var renamed = LocalShell(id: UUID(), folder: folder, agent: .claude, backend: .rosta)
    renamed.customTitle = "My Pinned Tab"
    try defaults.set(JSONEncoder().encode([unvisited, renamed]), forKey: "local.sessions")

    let local = LocalWorkspace(defaults: defaults, zmxCandidates: [])
    #expect(local.title(for: unvisited) == "mba · claude")

    local.applyBackgroundProbes(
      [
        unvisited.id: LocalTitleProcess.BackgroundProbe(agent: .claude, title: "Reiseplan for Kenya og Botswana"),
        renamed.id: LocalTitleProcess.BackgroundProbe(agent: .claude, title: "Other background title"),
      ],
      probedIDs: [unvisited.id, renamed.id]
    )

    let updatedUnvisited = try #require(local.sessions.first(where: { $0.id == unvisited.id }))
    #expect(updatedUnvisited.lastObservedTitle == "Reiseplan for Kenya og Botswana")
    #expect(local.title(for: updatedUnvisited) == "Reiseplan for Kenya og Botswana")
    #expect(LocalLiveAgents.shared.mark(for: unvisited.id) == .claude)

    let updatedRenamed = try #require(local.sessions.first(where: { $0.id == renamed.id }))
    #expect(local.title(for: updatedRenamed) == "My Pinned Tab")

    // Reload from defaults and verify the probed title survives even before the next probe runs.
    let reloaded = LocalWorkspace(defaults: defaults, zmxCandidates: [])
    let restored = try #require(reloaded.sessions.first(where: { $0.id == unvisited.id }))
    #expect(reloaded.title(for: restored) == "Reiseplan for Kenya og Botswana")
  }

  private func waitForLocalHost(in workspace: Workspace) async throws -> WorkspaceHost {
    let deadline = ContinuousClock.now + Readiness.deadline
    while workspace.localHosts.isEmpty, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    return try #require(workspace.localHosts.first)
  }

  private func makeKeeperSession(name: String, title: String, cwd: String) -> SessionSummary {
    SessionSummary(
      id: "keeper:\(name)",
      title: title,
      agent: "claude",
      source: "keeper",
      cwd: cwd,
      state: .idle,
      statusSource: .hook,
      updatedAt: .now,
      preview: nil
    )
  }
}
