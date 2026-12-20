import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct SettingsAuditFixTests {
  @Test func statusBarKeepAwakeUsesLocalAssertionWithoutLiveLoopbackHost() throws {
    let domain = "test-keepawake-local-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }

    let workspace = Workspace(defaults: defaults)
    let bar = WorkspaceStatusBar(
      workspace: workspace, backdrop: .tamokdalen, glassStyle: .subtleStep, reduceTransparency: false
    )
    #expect(!bar.hasHostManagedKeepAwake)
    #expect(WorkspaceKeepAwake.shouldHoldLocalAssertion(
      mode: .always, activeAgentCount: 0, hasHostManagedKeepAwake: bar.hasHostManagedKeepAwake
    ))
    #expect(WorkspaceKeepAwake.shouldHoldLocalAssertion(
      mode: .whileWorking, activeAgentCount: 1, hasHostManagedKeepAwake: bar.hasHostManagedKeepAwake
    ))
  }

  @Test func statusBarResetPreservesOptInMemoryUsageBadges() throws {
    let domain = "test-statusbar-reset-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }

    let settings = WorkspaceStatusBarSettings(defaults: defaults)
    settings.showSidebarMemory = true
    settings.showTabMemory = true
    #expect(settings.isStatusBarDefault)
    #expect(!settings.isDefault)

    settings.showListeningPorts = false
    #expect(!settings.isStatusBarDefault)
    settings.resetStatusBarDefaults()
    #expect(settings.isStatusBarDefault)
    #expect(settings.showListeningPorts)
    #expect(settings.showSidebarMemory)
    #expect(settings.showTabMemory)
  }

  @Test func preferredOpenInAppTracksObservableCatalogSelection() throws {
    let domain = "test-openin-sync-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }

    let zed = OpenInApp(id: "zed", name: "Zed", kind: .application(URL(filePath: "/Applications/Zed.app")))
    let cursor = OpenInApp(id: "cursor", name: "Cursor", kind: .application(URL(filePath: "/Applications/Cursor.app")))
    let workspace = Workspace(defaults: defaults)
    workspace.openIn = OpenInCatalog(fixed: [cursor, zed])
    #expect(workspace.preferredOpenInApp?.id == "cursor")
    workspace.openIn.setPreferred("zed", defaults: defaults)
    #expect(workspace.preferredOpenInApp?.id == "zed")
  }

  @Test func liveLoopbackHostOverridesLocalGitHubLookupsWhenDisabledFromPhone() async throws {
    let domain = "test-gh-precedence-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }

    let server = SettingsServer(lookups: true, undecided: false)
    let workspace = try Workspace(
      makeTransport: { _, _ in SettingsTransport(server: server) },
      records: OneRecord(endpoint: HostEndpoint(userInput: "http://127.0.0.1:47800")),
      defaults: defaults
    )
    await workspace.start(restoring: nil)
    let deadline = ContinuousClock.now + Readiness.deadline
    while workspace.localHosts.isEmpty, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    let host = try #require(workspace.localHosts.first)

    await workspace.setLocalGitHubLookups(true)
    #expect(workspace.pullRequestOptIn == .on)

    // Disabling GitHub lookups remotely on iOS immediately overrides the local preference.
    server.lookups = false
    host.store.apply(.settings(server.settings))
    #expect(workspace.pullRequestOptIn == .off)

    // Turning off locally persists through the loopback host without snapping back.
    server.lookups = true
    host.store.apply(.settings(server.settings))
    #expect(workspace.pullRequestOptIn == .on)
    await workspace.setLocalGitHubLookups(false)
    #expect(workspace.pullRequestOptIn == .off)
    await host.setConnected(false)
  }

  @Test func toolbarCustomizationSettingsIsolatesByUserDefaultsSuite() throws {
    let domainA = "test-toolbar-a-" + UUID().uuidString
    let domainB = "test-toolbar-b-" + UUID().uuidString
    let defaultsA = try #require(UserDefaults(suiteName: domainA))
    let defaultsB = try #require(UserDefaults(suiteName: domainB))
    defer {
      defaultsA.removePersistentDomain(forName: domainA)
      defaultsB.removePersistentDomain(forName: domainB)
    }

    let settingsA = ToolbarCustomizationSettings.shared(for: defaultsA)
    let settingsB = ToolbarCustomizationSettings.shared(for: defaultsB)
    settingsA.showRepoStats = false
    #expect(!settingsA.isDefault)
    #expect(settingsB.isDefault)
    settingsA.resetDefaults()
    #expect(settingsA.isDefault)
  }

  @Test func bundledHostUpdateRefusesToRestartFromNonApplicationsCopy() async {
    let home = URL(filePath: "/Users/example")
    let dmgCopy = BundledHostInstallation(
      app: URL(filePath: "/Volumes/Tamok Workspace/Tamok Workspace.app"),
      home: home,
      identifier: "com.hardmax.tamok.workspace"
    )
    #expect(!dmgCopy.installedInApplications)
    #expect(await !dmgCopy.restartIfOutdated())
  }
}
