import AppKit
import Foundation
import SwiftUI
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

@Suite(.timeLimit(.minutes(5)))
struct WorkspaceStatusBarTests {
  private static let now = Date(timeIntervalSince1970: 1_800_000_000)

  private func makeIsolatedDefaults() -> (UserDefaults, String) {
    let suite = "local.tamok.statusbar.test." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite) ?? .standard
    return (defaults, suite)
  }

  private func makeTempDirectory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appending(path: "tamok-statusbar-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  private func makeLocalWorkspace(defaults: UserDefaults, root: URL) -> LocalWorkspace {
    LocalWorkspace(
      defaults: defaults,
      home: root,
      environment: ["TAMOK_DATA_DIR": root.path],
      zmxCandidates: [],
      bundledHost: nil
    )
  }

  @Test func statusBarSettingsDefaultToAllVisibleAndPersist() {
    let (defaults, suite) = makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    let settings = WorkspaceStatusBarSettings(defaults: defaults)
    #expect(settings.isDefault)
    #expect(settings.barStyle == .hairlineFlat)
    #expect(settings.hasAnyPillEnabled)

    settings.showKeepAwake = false
    settings.showCLITools = false
    settings.showStatusBar = false
    settings.barStyle = .glassPills
    #expect(!settings.isDefault)

    let reloaded = WorkspaceStatusBarSettings(defaults: defaults)
    #expect(!reloaded.showStatusBar && !reloaded.showKeepAwake && !reloaded.showCLITools)
    #expect(reloaded.barStyle == .glassPills)
    #expect(reloaded.showUsageLimits && reloaded.showResources && reloaded.showListeningPorts)

    reloaded.resetDefaults()
    #expect(reloaded.isDefault)
    #expect(reloaded.barStyle == .hairlineFlat)
  }

  @Test func sharedSettingsInstanceSyncsForSameDefaultsSuite() {
    let (defaults, suite) = makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    let first = WorkspaceStatusBarSettings.shared(for: defaults)
    let second = WorkspaceStatusBarSettings.shared(for: defaults)
    #expect(first === second)
    first.showUsageLimits = false
    #expect(!second.showUsageLimits)
  }

  @Test func keepAwakeSettingsWireFallbackDefaultsAndAssertionLogic() async throws {
    let (defaults, suite) = makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    let root = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }

    let local = makeLocalWorkspace(defaults: defaults, root: root)
    let workspace = Workspace(defaults: defaults, local: local)
    let settings = WorkspaceKeepAwake.makeSettings(for: workspace, bundledHost: nil)

    #expect(settings.mode == .off)
    await settings.select(.whileWorking)
    #expect(settings.mode == .whileWorking)
    #expect(defaults.string(forKey: WorkspaceKeepAwake.fallbackDefaultsKey) == KeepAwakeMode.whileWorking.rawValue)

    #expect(!WorkspaceKeepAwake.shouldHoldLocalAssertion(
      mode: .off, activeAgentCount: 2, hasHostManagedKeepAwake: false
    ))
    #expect(!WorkspaceKeepAwake.shouldHoldLocalAssertion(
      mode: .whileWorking, activeAgentCount: 0, hasHostManagedKeepAwake: false
    ))
    #expect(WorkspaceKeepAwake.shouldHoldLocalAssertion(
      mode: .whileWorking, activeAgentCount: 1, hasHostManagedKeepAwake: false
    ))
    #expect(WorkspaceKeepAwake.shouldHoldLocalAssertion(
      mode: .always, activeAgentCount: 0, hasHostManagedKeepAwake: false
    ))
    #expect(!WorkspaceKeepAwake.shouldHoldLocalAssertion(
      mode: .always, activeAgentCount: 2, hasHostManagedKeepAwake: true
    ))
  }

  @Test func aggregatesActiveTerminalsResourcesAndListeningPorts() async throws {
    let (defaults, suite) = makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    let root = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }

    let local = makeLocalWorkspace(defaults: defaults, root: root)
    local.appendSession(LocalShell(id: UUID(), folder: root.path, agent: .claude, backend: .rosta))

    let workspace = Workspace(fixtures: Workspace.fixtures, defaults: defaults, local: local)
    let fixtureHost = try #require(workspace.hosts.first)
    await fixtureHost.setConnected(true)
    for _ in 0 ..< 50 where !fixtureHost.store.connection.isLive {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(fixtureHost.store.connection.isLive)

    let session = SessionSummary(
      id: "sess-1", title: "web-app", agent: "codex", source: "rosta",
      cwd: root.path, state: .working, statusSource: .hook, updatedAt: Self.now
    )
    fixtureHost.store.apply(.snapshot(seq: 99, sessions: [session]))
    fixtureHost.store.apply(.sessionResources(SessionResources(asOf: Self.now, sessions: [
      "sess-1": SessionResourceUsage(
        cpuPercent: 24.0, memoryBytes: 512 * 1_048_576, processes: 4, unreadable: 0,
        listeningPorts: [
          ListeningPort(port: 5173, host: "127.0.0.1", processName: "vite", pid: 400),
          ListeningPort(port: 3000, host: "127.0.0.1", processName: "node", pid: 401),
        ]
      ),
    ])))

    let summary = workspace.statusBarResourceSummary()
    #expect(summary.terminalCount == 2 && summary.agentCount >= 1)
    #expect(summary.totalCPUPercent == 24.0 && summary.totalMemoryBytes == 512 * 1_048_576)
    let ports = workspace.statusBarDetectedPorts()
    #expect(ports.map(\.port.port) == [3000, 5173])
    #expect(ports.first?.localURLString == "http://127.0.0.1:3000")
    await fixtureHost.setConnected(false)
  }

  @Test func formatsResourceSummaryStrings() {
    let summary = WorkspaceResourceSummary(
      rows: [], terminalCount: 3, agentCount: 2,
      totalCPUPercent: 18.4, totalMemoryBytes: 1_610_612_736
    )
    #expect(summary.pillTitle == "3 terminals · 2 agents")
    #expect(summary.compactMetrics(locale: Locale(identifier: "en_US")) == "18% · 1.5 GB")
  }

  @Test(arguments: WorkspaceBackdrop.allCases)
  func statusBarAndSettingsRenderAcrossAllBackdrops(backdrop: WorkspaceBackdrop) throws {
    _ = NSApplication.shared
    let (defaults, suite) = makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }
    let root = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }

    let local = makeLocalWorkspace(defaults: defaults, root: root)
    let workspace = Workspace(defaults: defaults, local: local)
    let settings = WorkspaceStatusBarSettings(defaults: defaults)
    let keepAwake = HostKeepAwakeSettings(readMode: { .whileWorking }, writeMode: { _ in true })

    for barStyle in WorkspaceStatusBarStyle.allCases {
      settings.barStyle = barStyle
      for style in WorkspaceGlassStyle.allCases {
        for solid in [false, true] {
          let bar = WorkspaceStatusBar(
            workspace: workspace, backdrop: backdrop, glassStyle: style, reduceTransparency: solid,
            settings: settings, keepAwake: keepAwake, externalKeepAwakeReader: { [] }
          )
          .frame(width: 920)
          .environment(\.colorScheme, backdrop.colorScheme)
          let renderer = ImageRenderer(content: bar)
          renderer.scale = 1
          let image = try #require(renderer.cgImage)
          #expect(image.width >= 900 && image.height >= 24)
        }
      }
    }
    settings.barStyle = .hairlineFlat

    settings.showStatusBar = false
    let hidden = VStack(spacing: 0) {
      Color.clear.frame(height: 4)
      WorkspaceStatusBar(
        workspace: workspace, backdrop: backdrop, reduceTransparency: true,
        settings: settings, keepAwake: keepAwake, externalKeepAwakeReader: { [] }
      )
    }
    .frame(width: 600)
    let hiddenRenderer = ImageRenderer(content: hidden)
    hiddenRenderer.scale = 1
    #expect(try #require(hiddenRenderer.cgImage).height == 4)

    let settingsView = Form {
      WorkspaceSettingsView(local: local, workspace: workspace, statusBarSettings: settings)
    }
    .frame(width: 520, height: 420)
    .environment(\.colorScheme, backdrop.colorScheme)
    let settingsRenderer = ImageRenderer(content: settingsView)
    settingsRenderer.scale = 1
    #expect(settingsRenderer.cgImage != nil)
  }

  @Test func externalKeepAwakeReaderFiltersDaemonsOwnPIDAndDeduplicates() {
    let assertions: [Int32: [[String: Any]]] = [
      100: [["AssertType": "PreventUserIdleDisplaySleep", "AssertLevel": 255]],
      101: [["AssertType": "PreventUserIdleSystemSleep", "AssertLevel": 255]],
      102: [["AssertType": "PreventUserIdleDisplaySleep", "AssertLevel": 255]],
      103: [["AssertType": "PreventUserIdleSystemSleep", "AssertLevel": 255]],
      200: [
        ["AssertType": "PreventUserIdleSystemSleep", "AssertLevel": 255],
        ["AssertType": "PreventUserIdleDisplaySleep", "AssertLevel": 255],
      ],
      201: [["AssertType": "PreventUserIdleSystemSleep", "AssertLevel": 0]],
      202: [["AssertType": "BackgroundTask", "AssertLevel": 255]],
      203: [["AssertType": "NoIdleSleepAssertion", "AssertLevel": 255, "Process Name": "Amphetamine"]],
    ]
    let names: [Int32: String] = [
      100: "TamokWorkspace",
      101: "tamok-host",
      102: "powerd",
      103: "WindowServer",
      200: "caffeinate",
      201: "caffeinate",
      202: "some-tool",
    ]
    let blockers = ExternalKeepAwakeReader.parse(
      assertionsByPID: assertions,
      ownPID: 100,
      resolveProcessName: { names[$0] }
    )
    #expect(blockers == [
      ExternalKeepAwakeBlocker(pid: 203, processName: "Amphetamine", assertionType: "NoIdleSleepAssertion"),
      ExternalKeepAwakeBlocker(pid: 200, processName: "caffeinate", assertionType: "PreventUserIdleDisplaySleep"),
    ])

    let offWithExternal = KeepAwakePillPresentation(mode: .off, externalBlockers: [blockers[1]])
    #expect(offWithExternal.isActive)
    #expect(offWithExternal.iconName == "cup.and.saucer.fill")
    #expect(offWithExternal.label == "External")
    #expect(offWithExternal.tooltip == "External Keep Awake active: caffeinate (PID 200)")

    let onWithExternal = KeepAwakePillPresentation(mode: .whileWorking, externalBlockers: [blockers[1]])
    #expect(onWithExternal.label == "While Working")
    #expect(onWithExternal.tooltip.contains("caffeinate (PID 200)"))

    let offWithoutExternal = KeepAwakePillPresentation(mode: .off, externalBlockers: [])
    #expect(!offWithoutExternal.isActive)
    #expect(offWithoutExternal.iconName == "cup.and.saucer")
    #expect(offWithoutExternal.label == "Off")

    let keepAwake = HostKeepAwakeSettings(readMode: { .off }, writeMode: { _ in true })
    let popoverRenderer = ImageRenderer(
      content: KeepAwakePopover(settings: keepAwake, externalBlockers: blockers) { _ in }
    )
    popoverRenderer.scale = 1
    #expect(popoverRenderer.cgImage != nil)
  }

  @Test func cliToolsPopoverRendersInstallUpdateAndCompactCopyButtons() async throws {
    _ = NSApplication.shared
    let inspector = CLIUpdateInspector(
      bundledHostHelper: nil,
      searchDirectories: ["/fake/bin"],
      runVersion: { exe, _, _, _ in
        exe.hasSuffix("/claude") ? Data("2.1.332 (Claude Code)\n".utf8) : nil
      },
      isExecutable: { $0 == "/fake/bin/claude" }
    )
    let store = CLIUpdateStore(inspector: inspector)
    await store.inspect()
    let renderer = ImageRenderer(
      content: CLIToolsPopover(
        store: store,
        canRunInTerminal: true,
        onRefresh: {},
        onCopyCommand: { _ in },
        onRunInTerminal: { _ in }
      )
    )
    renderer.scale = 1
    let image = try #require(renderer.cgImage)
    #expect(image.width >= 380 && image.height >= 200)
  }
}

extension WorkspaceStatusBarTests {
  @Test func sidebarFolderIconStylesPersistAndRender() throws {
    _ = NSApplication.shared
    let (defaults, suite) = makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = WorkspaceAppearanceStore(defaults: defaults)
    #expect(store.folderIconStyle == .aurora)
    #expect(store.isDefault)

    store.folderIconStyle = .slate
    #expect(!store.isDefault)
    #expect(WorkspaceAppearanceStore(defaults: defaults).folderIconStyle == .slate)

    store.folderIconStyle = .monochrome
    #expect(WorkspaceAppearanceStore(defaults: defaults).folderIconStyle == .monochrome)

    store.resetDefaults()
    #expect(store.folderIconStyle == .aurora && store.isDefault)

    for style in SidebarFolderIconStyle.allCases {
      for scheme in [ColorScheme.dark, .light] {
        let view = SidebarFolderMark(style: style, size: 16).environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        #expect(image.width == 32 && image.height == 32)
      }
    }
  }

  @Test func systemAppearanceFollowsColorSchemeAndPersistsDarkPreference() {
    _ = NSApplication.shared
    let (defaults, suite) = makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    let store = WorkspaceAppearanceStore(defaults: defaults)
    #expect(!store.followsSystemAppearance)
    #expect(store.backdropSelection == .tamokdalen)
    #expect(store.preferredColorScheme == .dark)
    #expect(store.resolvedBackdrop(for: .light) == .tamokdalen)

    store.backdropSelection = .system
    #expect(store.followsSystemAppearance)
    #expect(store.preferredColorScheme == nil)
    #expect(store.systemDarkBackdrop == .tamokdalen)
    #expect(store.resolvedBackdrop(for: .dark) == .tamokdalen)
    #expect(store.resolvedBackdrop(for: .light) == .light)
    #expect(!store.isDefault)

    store.systemDarkBackdrop = .dark
    let reloaded = WorkspaceAppearanceStore(defaults: defaults)
    #expect(reloaded.followsSystemAppearance)
    #expect(reloaded.backdropSelection == .system)
    #expect(reloaded.systemDarkBackdrop == .dark)
    #expect(reloaded.resolvedBackdrop(for: .dark) == .dark)
    #expect(reloaded.resolvedBackdrop(for: .light) == .light)

    let picker = WorkspaceAppearancePicker(appearance: reloaded, showsToolbarCustomization: false)
      .frame(width: 560)
    let renderer = ImageRenderer(content: picker)
    renderer.scale = 1
    #expect(renderer.cgImage != nil)

    reloaded.resetDefaults()
    #expect(!reloaded.followsSystemAppearance && reloaded.backdrop == .tamokdalen && reloaded.isDefault)
  }
}
