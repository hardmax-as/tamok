import AppKit
import SwiftUI
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// Tests for Mac Workspace chrome polish (`TAM-259`, `TAM-261`, `TAM-263`, `TAM-266`, `TAM-267`, `TAM-268`).
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct WorkspacePolishTests {
  // MARK: TAM-263 — Wordmark & energy-safe cursor blink

  @Test func wordmarkCursorBlinksAtElevenHundredMillisecondsOnlyWhenActive() {
    #expect(WorkspaceCursorBlink.period == 1.1)
    #expect(WorkspaceCursorBlink.shouldBlink(reduceMotion: false, controlActiveState: .key, scenePhase: .active))
    #expect(WorkspaceCursorBlink.shouldBlink(reduceMotion: false, controlActiveState: .active, scenePhase: .active))
    #expect(!WorkspaceCursorBlink.shouldBlink(reduceMotion: true, controlActiveState: .key, scenePhase: .active))
    #expect(!WorkspaceCursorBlink.shouldBlink(reduceMotion: false, controlActiveState: .inactive, scenePhase: .active))
    #expect(!WorkspaceCursorBlink.shouldBlink(reduceMotion: false, controlActiveState: .key, scenePhase: .inactive))
    #expect(!WorkspaceCursorBlink.shouldBlink(reduceMotion: false, controlActiveState: .key, scenePhase: .background))

    // Active steps(1) phase: visible in [0, 0.55), hidden in [0.55, 1.1).
    let origin = Date(timeIntervalSinceReferenceDate: 0)
    #expect(WorkspaceCursorBlink.isVisible(at: origin.addingTimeInterval(0.0), shouldBlink: true))
    #expect(WorkspaceCursorBlink.isVisible(at: origin.addingTimeInterval(0.50), shouldBlink: true))
    #expect(!WorkspaceCursorBlink.isVisible(at: origin.addingTimeInterval(0.60), shouldBlink: true))
    #expect(!WorkspaceCursorBlink.isVisible(at: origin.addingTimeInterval(1.05), shouldBlink: true))
    #expect(WorkspaceCursorBlink.isVisible(at: origin.addingTimeInterval(1.15), shouldBlink: true))

    // Steady when inactive, occluded, or Reduce Motion is enabled.
    #expect(WorkspaceCursorBlink.isVisible(at: origin.addingTimeInterval(0.80), shouldBlink: false))
  }

  // MARK: TAM-266 — Backdrops, Liquid Glass styles, persistence, onboarding & 0-fps static cache

  @Test func appearanceStoreDefaultsPersistAndGateOnboardingCleanly() throws {
    #expect(WorkspaceBackdrop.allCases == [.tamokdalen, .dark, .light])
    #expect(WorkspaceGlassStyle.allCases == [
      .subtleStep, .monolithGlass, .auroraVeil, .auroraCrown, .reededAuroraGlass,
    ])
    #expect(WorkspaceBackdrop.tamokdalen.colorScheme == .dark)
    #expect(WorkspaceBackdrop.dark.colorScheme == .dark)
    #expect(WorkspaceBackdrop.light.colorScheme == .light)

    // Nil defaults (unit tests / fixtures) never trigger unexpected onboarding sheets.
    let ephemeral = WorkspaceAppearanceStore()
    #expect(ephemeral.backdrop == .tamokdalen)
    #expect(ephemeral.glassStyle == .subtleStep)
    #expect(ephemeral.selectionSummary == "Tamokdalen · Subtle Step")
    #expect(!ephemeral.shouldPresentOnboarding)

    let suite = "tamok.appearance." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    // Genuine first run presents onboarding with Tamokdalen + Subtle Step as default.
    let firstRun = WorkspaceAppearanceStore(defaults: defaults, returningUser: false)
    #expect(firstRun.shouldPresentOnboarding)
    firstRun.backdrop = .light
    firstRun.glassStyle = .reededAuroraGlass
    firstRun.completeOnboarding()
    #expect(!firstRun.shouldPresentOnboarding)

    // Persisted values reload cleanly and onboarding stays completed.
    let reloaded = WorkspaceAppearanceStore(defaults: defaults, returningUser: false)
    #expect(reloaded.backdrop == .light)
    #expect(reloaded.glassStyle == .reededAuroraGlass)
    #expect(!reloaded.shouldPresentOnboarding)

    reloaded.resetDefaults()
    #expect(reloaded.backdrop == .tamokdalen && reloaded.glassStyle == .subtleStep)

    // Returning users with an existing layout never get blocked by onboarding.
    let suiteReturning = "tamok.appearance.returning." + UUID().uuidString
    let returningDefaults = try #require(UserDefaults(suiteName: suiteReturning))
    defer { returningDefaults.removePersistentDomain(forName: suiteReturning) }
    let returning = WorkspaceAppearanceStore(defaults: returningDefaults, returningUser: true)
    #expect(!returning.shouldPresentOnboarding)
  }

  @Test func glassTextureCacheRendersOncePerCombinationWithZeroRedraws() {
    let cache = WorkspaceGlassTextureCache()
    for backdrop in WorkspaceBackdrop.allCases {
      for style in WorkspaceGlassStyle.allCases {
        let before = cache.renderCount
        let first = cache.image(for: backdrop, style: style, region: .sidebar)
        let second = cache.image(for: backdrop, style: style, region: .sidebar)
        #expect(cache.renderCount == before + 1)
        #expect(first === second)
        #expect(first.size.width > 0 && first.size.height > 0)
      }
    }
    #expect(cache.renderCount == WorkspaceBackdrop.allCases.count * WorkspaceGlassStyle.allCases.count)
  }

  @Test func selectionColorIsNeutralAndSolidWindowColorsAreOpaqueInAllBackdrops() {
    for name in [NSAppearance.Name.darkAqua, .aqua] {
      let appearance = NSAppearance(named: name)
      appearance?.performAsCurrentDrawingAppearance {
        let color = NSColor(WorkspaceChrome.selection).usingColorSpace(.sRGB)
        #expect(WorkspaceChromeTests.isNeutral(color))
      }
    }
    for backdrop in WorkspaceBackdrop.allCases {
      let solid = WorkspaceChrome.solidNSWindowColor(for: backdrop)
      #expect(solid.alphaComponent == 1)
    }
  }

  @Test func appearancePickerAndOnboardingHostCleanly() {
    let store = WorkspaceAppearanceStore()
    let picker = NSHostingView(rootView: WorkspaceAppearancePicker(appearance: store))
    picker.frame = NSRect(x: 0, y: 0, width: 540, height: 340)
    picker.layoutSubtreeIfNeeded()
    #expect(picker.fittingSize.height > 0)

    let sheet = NSHostingView(rootView: WorkspaceOnboardingSheet(appearance: store) {})
    sheet.frame = NSRect(x: 0, y: 0, width: 560, height: 460)
    sheet.layoutSubtreeIfNeeded()
    #expect(sheet.fittingSize.height > 0)
  }

  // MARK: TAM-267 — Mirror removed from browse picker

  @Test func browsePickerExposesOnlyRepositoriesAndInbox() throws {
    let view = NSHostingView(rootView: WorkspaceBrowsePicker(selection: .constant(.folder)))
    view.frame = NSRect(x: 0, y: 0, width: 260, height: 34)
    view.layoutSubtreeIfNeeded()
    var pending: [NSView] = [view]
    var found: NSSegmentedControl?
    while let next = pending.popLast(), found == nil {
      found = next as? NSSegmentedControl
      pending += next.subviews
    }
    let picker = try #require(found)
    #expect(picker.segmentCount == 2)
    #expect((0 ..< 2).map { picker.label(forSegment: $0) } == ["Repositories", "Inbox"])
  }

  // MARK: TAM-268 — Command-held tab shortcut hint visibility

  @Test func commandModifierStateTracksCommandOnlyAndResetsOnResign() {
    var state = CommandModifierState()
    #expect(!state.isCommandHeld)

    state.update(flags: .command)
    #expect(state.isCommandHeld)

    // Shift + Command still keeps Command-only check clean while Control/Option suppress ⌘N hints.
    state.update(flags: [.command, .option])
    #expect(!state.isCommandHeld)

    state.update(flags: [.command, .control])
    #expect(!state.isCommandHeld)

    state.update(flags: .command)
    #expect(state.isCommandHeld)

    // Window/app resign resets cleanly so hints never stick.
    state.reset()
    #expect(!state.isCommandHeld)

    // Hover close precedence: close button always suppresses ⌘N even while holding Command.
    #expect(!CommandModifierState.showsShortcutHint(commandHeld: false, showsClose: false, hasNumber: true))
    #expect(CommandModifierState.showsShortcutHint(commandHeld: true, showsClose: false, hasNumber: true))
    #expect(!CommandModifierState.showsShortcutHint(commandHeld: true, showsClose: true, hasNumber: true))
    #expect(!CommandModifierState.showsShortcutHint(commandHeld: true, showsClose: false, hasNumber: false))

    let monitor = CommandKeyMonitor()
    monitor.apply(flags: .command)
    #expect(monitor.isCommandHeld)
    monitor.reset()
    #expect(!monitor.isCommandHeld)
  }

  // MARK: TAM-259 & TAM-261 — Toolbar and Broadcast sidebar action

  @Test func inspectorToolbarAndBroadcastActionHostCleanly() {
    let inspector = WorkspaceInspector()
    let toolbar = NSHostingView(rootView: WorkspaceInspectorToolbar(inspector: inspector))
    toolbar.frame = NSRect(x: 0, y: 0, width: 80, height: 28)
    toolbar.layoutSubtreeIfNeeded()
    #expect(toolbar.fittingSize.width > 0)

    let workspace = Workspace()
    #expect(WorkspaceBroadcast.offers(in: workspace).isEmpty)
    let broadcastAction = NSHostingView(rootView: BroadcastSidebarAction(workspace: workspace) {})
    broadcastAction.frame = NSRect(x: 0, y: 0, width: 255, height: 60)
    broadcastAction.layoutSubtreeIfNeeded()
    #expect(broadcastAction.fittingSize.height > 0)
  }
}
