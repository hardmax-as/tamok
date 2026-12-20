import AppKit
import Foundation
import SwiftUI
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct WindowChromeTests {
  private let key = HostSessionKey(hostId: "ridge", sessionId: "review")

  private func layout() -> WorkspaceLayout {
    var layout = WorkspaceLayout()
    layout.select(key)
    return layout
  }

  @Test func zoomAndEqualizeApplyOnlyToASplitAndCloseEndsTheZoom() {
    var layout = layout()
    layout.toggleSplitZoom()
    layout.equalizeSplits()
    #expect(!layout.isZoomed && layout.leadingShare == 0.5)
    layout.split(.down)
    layout.toggleSplitZoom()
    #expect(layout.isZoomed)
    layout.resize(leadingShare: 0.7)
    layout.equalizeSplits()
    #expect(layout.leadingShare == 0.5)
    layout.toggleSplitZoom()
    #expect(!layout.isZoomed)
    layout.toggleSplitZoom()
    layout.close()
    #expect(!layout.isSplit && !layout.isZoomed && !layout.isStacked)
  }

  @Test func savedSplitDirectionsRestore() throws {
    var layout = layout()
    layout.split()
    let saved = try #require(layout.saved)
    #expect(!saved.contains("stacked") && !saved.contains("zoomed"))
    let restored = WorkspaceLayout.restored(from: saved)
    #expect(restored == layout && !restored.isStacked)
    var stacked = self.layout()
    stacked.split(.down)
    stacked.toggleSplitZoom()
    #expect(WorkspaceLayout.restored(from: stacked.saved) == stacked)
  }

  @Test func commandNumbersSelectTheMatchingTabOfTheFocusedSplit() {
    var layout = layout()
    layout.newTab()
    layout.newTab()
    let tabs = layout.focusedSplit.tabs
    layout.selectTab(number: 1)
    #expect(layout.focused == tabs[0])
    layout.selectTab(number: 3)
    #expect(layout.focused == tabs[2])
    layout.selectTab(number: 9)
    layout.selectTab(number: 0)
    #expect(layout.focused == tabs[2])
  }

  @Test func openInListsOnlyInstalledAppsInMenuOrder() {
    let installed: [String: URL] = [
      "dev.zed.Zed-Preview": URL(filePath: "/Applications/Zed Preview.app"),
      "com.apple.Terminal": URL(filePath: "/System/Applications/Utilities/Terminal.app"),
      "com.apple.finder": URL(filePath: "/System/Library/CoreServices/Finder.app"),
      "com.mitchellh.ghostty": URL(filePath: "/Applications/Ghostty.app"),
    ]
    let apps = OpenInApp.installed { installed[$0] }
    #expect(apps.map(\.id) == ["zed", "ghostty", "terminal", "editor", "finder"])
    #expect(apps.first?.kind == .application(URL(filePath: "/Applications/Zed Preview.app")))
    #expect(apps.first { $0.id == "editor" }?.kind == .editorVariable)
    #expect(OpenInApp.preferred(in: apps, remembered: "terminal")?.id == "terminal")
    #expect(OpenInApp.preferred(in: apps, remembered: "cursor")?.id == "zed")
    #expect(OpenInApp.preferred(in: apps, remembered: nil)?.id == "zed")
    let finderOnly = OpenInApp.installed { $0 == "com.apple.finder" ? installed[$0] : nil }
    #expect(OpenInApp.preferred(in: finderOnly, remembered: nil)?.id == "finder")
  }

  @Test func completionMarkUsesAuroraInBothAppearances() throws {
    let (symbol, color) = try #require(TabStatusMark.symbol(for: .done))
    #expect(symbol == "checkmark.circle")
    for (scheme, expected) in [(ColorScheme.light, [27, 119, 82]), (.dark, [89, 227, 167])] {
      var environment = EnvironmentValues()
      environment.colorScheme = scheme
      let resolved = color.resolve(in: environment)
      #expect([resolved.red, resolved.green, resolved.blue].map { Int(($0 * 255).rounded()) } == expected)
    }
  }

  @Test func titleBarDoubleClickFollowsTheSystemSetting() throws {
    #expect(TitleBarDoubleClick.action(setting: nil, legacyMinimize: false) == .zoom)
    #expect(TitleBarDoubleClick.action(setting: nil, legacyMinimize: true) == .minimize)
    #expect(TitleBarDoubleClick.action(setting: "Maximize", legacyMinimize: true) == .zoom)
    #expect(TitleBarDoubleClick.action(setting: "Fill", legacyMinimize: false) == .zoom)
    #expect(TitleBarDoubleClick.action(setting: "Minimize", legacyMinimize: false) == .minimize)
    #expect(TitleBarDoubleClick.action(setting: "None", legacyMinimize: false) == .none)

    // System Settings writes the global domain, which every defaults object searches. A suite's own value stands in.
    let suite = "tamok.double-click." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("Minimize", forKey: "AppleActionOnDoubleClick")
    #expect(TitleBarDoubleClick.systemAction(defaults) == .minimize)
    defaults.set("None", forKey: "AppleActionOnDoubleClick")
    #expect(TitleBarDoubleClick.systemAction(defaults) == .none)
  }

  @Test func windowMaterialsStayActiveUnlessTransparencyIsReduced() {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 120),
      styleMask: [.titled], backing: .buffered, defer: true
    )
    let effect = NSVisualEffectView()
    effect.state = .followsWindowActiveState
    let nested = NSVisualEffectView()
    effect.addSubview(nested)
    window.contentView?.addSubview(effect)
    WorkspaceWindowSurface.SurfaceView.keepMaterialsActive(in: window, active: true)
    #expect(effect.state == .active && nested.state == .active)
    WorkspaceWindowSurface.SurfaceView.keepMaterialsActive(in: window, active: false)
    #expect(effect.state == .followsWindowActiveState && nested.state == .followsWindowActiveState)
    #expect(!window.isVisible)
  }

  @Test func tabStatusMarksCoverEverySessionState() {
    #expect(TabStatusMark.symbol(for: .working)?.0 == "asterisk")
    #expect(TabStatusMark.symbol(for: .idle)?.0 == "moon.zzz")
    #expect(TabStatusMark.symbol(for: .needsYou(reason: .permission))?.0 == "exclamationmark.circle.fill")
    #expect(TabStatusMark.symbol(for: .failed)?.0 == "xmark.circle.fill")
    #expect(TabStatusMark.symbol(for: .done)?.0 == "checkmark.circle")
    #expect(TabStatusMark.symbol(for: .unknown) == nil)
    #expect(TabStatusMark.symbol(for: nil) == nil)
  }
}
