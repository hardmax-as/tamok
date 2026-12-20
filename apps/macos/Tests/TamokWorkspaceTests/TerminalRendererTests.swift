import AppKit
import Darwin
import Metal
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct TerminalRendererTests {
  @Test func metalDrawsOnlyWhileTheTerminalIsInAWindowOrWarm() throws {
    _ = NSApplication.shared
    try #require(MTLCreateSystemDefaultDevice() != nil, "this Mac has no Metal device")
    let terminal = LocalTerminal()
    terminal.warmth = TerminalWarmth(capacity: 0)
    terminal.prefersMetal = true
    #expect(!terminal.renderer.isUsingMetalRenderer)

    let window = FixtureKeyboardWindow()
    window.contentView = terminal
    #expect(terminal.renderer.isUsingMetalRenderer)

    // With no warm places, a hidden tab's terminal leaves the window and gives its Metal resources back.
    window.contentView = nil
    #expect(!terminal.renderer.isUsingMetalRenderer)
    window.contentView = terminal
    #expect(terminal.renderer.isUsingMetalRenderer)
  }

  /// Workspace keeps recently hidden tabs warm so switching across active folder tabs never rebuilds Metal.
  @Test func thePreviouslyShownTerminalKeepsMetal() throws {
    _ = NSApplication.shared
    try #require(MTLCreateSystemDefaultDevice() != nil, "this Mac has no Metal device")
    #expect(TerminalWarmth.shared.capacity == 6)
    let warmth = TerminalWarmth(capacity: 1)
    let tabs = (0 ..< 3).map { _ in LocalTerminal() }
    for tab in tabs {
      tab.warmth = warmth
      tab.prefersMetal = true
      tab.drawableReleaseDelay = .zero
    }
    let window = FixtureKeyboardWindow()
    func show(_ index: Int) {
      window.contentView = tabs[index]
    }
    func metal() -> [Bool] {
      tabs.map(\.renderer.isUsingMetalRenderer)
    }

    show(0)
    show(1)
    #expect(metal() == [true, true, false]) // 1 shown, 0 warm
    show(0)
    show(1)
    #expect(metal() == [true, true, false]) // back and forth keeps both
    show(2)
    #expect(metal() == [false, true, true]) // 1 is the previous tab; 0 goes cold
  }

  /// Tabs share one window and swap its content; with room for two, the two most recently shown hidden ones
  /// stay warm.
  @Test func theMostRecentlyShownHiddenTerminalsKeepMetalUpToTheCapacity() throws {
    _ = NSApplication.shared
    try #require(MTLCreateSystemDefaultDevice() != nil, "this Mac has no Metal device")
    let warmth = TerminalWarmth(capacity: 2)
    let tabs = (0 ..< 4).map { _ in LocalTerminal() }
    for tab in tabs {
      tab.warmth = warmth
      tab.prefersMetal = true
      tab.drawableReleaseDelay = .zero
    }
    let window = FixtureKeyboardWindow()
    func show(_ index: Int) {
      window.contentView = tabs[index]
    }
    func metal() -> [Bool] {
      tabs.map(\.renderer.isUsingMetalRenderer)
    }

    show(0)
    show(1)
    show(2)
    #expect(metal() == [true, true, true, false]) // 2 shown, 1 and 0 warm
    show(3)
    #expect(metal() == [false, true, true, true]) // 0 is the oldest hidden one and goes cold
    show(0)
    #expect(metal() == [true, false, true, true]) // 0 comes back; 1 is now the oldest hidden one
    #expect(warmth.isWarm(tabs[3]) && warmth.isWarm(tabs[2]) && !warmth.isWarm(tabs[1]))
  }

  /// A warm hidden terminal keeps Metal but shrinks its drawable to one pixel, so its full-size surfaces are freed
  /// (TAM-158); it gets the size back before it re-enters the window. The terminal in the window keeps its size.
  @Test func aWarmHiddenTerminalGivesBackItsDrawablesUntilItReturns() throws {
    _ = NSApplication.shared
    try #require(MTLCreateSystemDefaultDevice() != nil, "this Mac has no Metal device")
    let warmth = TerminalWarmth(capacity: 1)
    let tabs = (0 ..< 3).map { _ in LocalTerminal() }
    for tab in tabs {
      tab.warmth = warmth
      tab.prefersMetal = true
      tab.drawableReleaseDelay = .zero
    }
    let window = FixtureKeyboardWindow()
    func size(_ index: Int) -> CGSize? {
      HiddenDrawables.layer(of: tabs[index].renderer)?.drawableSize
    }
    let pixel = CGSize(width: 1, height: 1)

    window.contentView = tabs[0]
    let full = try #require(size(0))
    #expect(full.width > 1 && full.height > 1)
    window.contentView = tabs[1]
    #expect(tabs[0].renderer.isUsingMetalRenderer, "the previous tab stays warm")
    #expect(size(0) == pixel && tabs[0].hiddenDrawables.saved == full)
    #expect(size(1) == full, "the shown terminal draws at full size")

    window.contentView = tabs[0]
    #expect(size(0) == full && tabs[0].hiddenDrawables.saved == nil, "the size is back before it draws")
    #expect(size(1) == pixel)
    tabs[0].renderer.drawMetalFrameNow()

    window.contentView = tabs[2]
    #expect(!tabs[1].renderer.isUsingMetalRenderer && tabs[1].hiddenDrawables.saved == nil, "a cold one has none")
    #expect(size(0) == pixel)
    let otherWindow = FixtureKeyboardWindow()
    otherWindow.contentView = tabs[0]
    #expect(size(0) == full)
    #expect(tabs[1].window == nil && tabs[1].renderer.isUsingMetalRenderer, "the cold hidden tab became warm")
    #expect(size(1) == pixel && tabs[1].hiddenDrawables.saved == full)
    window.contentView = tabs[1]
    #expect(size(1) == full && tabs[1].hiddenDrawables.saved == nil)
  }

  /// Shrinking and restoring a warm hidden terminal's drawable preserves its theme palette, dynamic contrast ratio,
  /// and Liquid Glass / Reduce Transparency opacity, and accepts theme updates upon return.
  @Test func warmHiddenTerminalPreservesThemeContrastAndTransparencyAcrossReturn() throws {
    _ = NSApplication.shared
    try #require(MTLCreateSystemDefaultDevice() != nil, "this Mac has no Metal device")
    let warmth = TerminalWarmth(capacity: 1)
    let first = LocalTerminal()
    let second = LocalTerminal()
    for tab in [first, second] {
      tab.warmth = warmth
      tab.prefersMetal = true
      tab.drawableReleaseDelay = .zero
    }
    let window = FixtureKeyboardWindow()
    window.contentView = first
    let full = try #require(HiddenDrawables.layer(of: first.renderer)?.drawableSize)
    first.applyTerminalTheme(
      .palette(for: .light),
      minimumContrastRatio: TerminalContrastLevel.high.ratio,
      reduceTransparency: false
    )
    #expect(first.renderer.minimumContrastRatio == TerminalContrastLevel.high.ratio)
    #expect(first.renderer.backgroundOpacity == 0)

    // Hide `first` while keeping it warm; drawable shrinks to 1x1 without losing theme settings.
    window.contentView = second
    #expect(first.renderer.isUsingMetalRenderer)
    #expect(HiddenDrawables.layer(of: first.renderer)?.drawableSize == CGSize(width: 1, height: 1))
    #expect(first.appliedTheme?.palette == .light)
    #expect(first.renderer.minimumContrastRatio == TerminalContrastLevel.high.ratio)
    #expect(first.renderer.backgroundOpacity == 0)

    // Return `first` to the window: drawable restores before drawing and theme updates still apply.
    window.contentView = first
    #expect(HiddenDrawables.layer(of: first.renderer)?.drawableSize == full)
    #expect(first.hiddenDrawables.saved == nil)
    #expect(first.renderer.minimumContrastRatio == TerminalContrastLevel.high.ratio)
    #expect(first.renderer.backgroundOpacity == 0)
    first.applyTerminalTheme(
      .palette(for: .dark),
      minimumContrastRatio: TerminalContrastLevel.standard.ratio,
      reduceTransparency: true
    )
    #expect(first.appliedTheme?.palette == .dark)
    #expect(first.renderer.minimumContrastRatio == TerminalContrastLevel.standard.ratio)
    #expect(first.renderer.backgroundOpacity == 1)
    first.renderer.drawMetalFrameNow()
  }

  @Test func aClosedTerminalDoesNotStayWarm() throws {
    _ = NSApplication.shared
    try #require(MTLCreateSystemDefaultDevice() != nil, "this Mac has no Metal device")
    let warmth = TerminalWarmth(capacity: 1)
    let closing = LocalTerminal()
    let other = LocalTerminal()
    for terminal in [closing, other] {
      terminal.warmth = warmth
      terminal.prefersMetal = true
    }
    let window = FixtureKeyboardWindow()
    window.contentView = closing
    window.contentView = other
    try #require(closing.renderer.isUsingMetalRenderer) // hidden and warm
    closing.terminate()
    #expect(!closing.renderer.isUsingMetalRenderer)
    #expect(!warmth.isWarm(closing))
  }

  @Test func coreGraphicsTerminalsStayOnCoreGraphicsWhenWarm() {
    _ = NSApplication.shared
    let warmth = TerminalWarmth(capacity: 1)
    let terminal = LocalTerminal()
    terminal.warmth = warmth
    terminal.prefersMetal = false
    let window = FixtureKeyboardWindow()
    window.contentView = terminal
    window.contentView = nil
    #expect(warmth.isWarm(terminal))
    #expect(!terminal.renderer.isUsingMetalRenderer)
  }

  /// SwiftTerm makes its Metal layer opaque exactly when the background opacity is 1.
  @Test func metalTerminalFollowsReduceTransparency() throws {
    _ = NSApplication.shared
    try #require(MTLCreateSystemDefaultDevice() != nil, "this Mac has no Metal device")
    let terminal = LocalTerminal()
    terminal.prefersMetal = true
    let window = FixtureKeyboardWindow()
    window.contentView = terminal
    try #require(terminal.renderer.isUsingMetalRenderer)
    for reduce in [true, false, true] {
      terminal.applyAppearance(reduceTransparency: reduce)
      #expect(terminal.renderer.backgroundOpacity == (reduce ? 1 : 0))
      #expect(!terminal.renderer.translucentCellBackgrounds)
    }
  }

  @Test func coreGraphicsChoiceKeepsMetalOff() {
    _ = NSApplication.shared
    let terminal = LocalTerminal()
    terminal.prefersMetal = false
    let window = FixtureKeyboardWindow()
    window.contentView = terminal
    #expect(!terminal.renderer.isUsingMetalRenderer)
  }

  @Test func coreGraphicsIsChosenOnlyByName() {
    #expect(TerminalRenderer.prefersMetal([:]))
    #expect(TerminalRenderer.prefersMetal(["TAMOK_TERMINAL_RENDERER": "metal"]))
    #expect(!TerminalRenderer.prefersMetal(["TAMOK_TERMINAL_RENDERER": "coregraphics"]))
  }

  @Test func displayLinkChoiceKeepsAValueFromTheLaunchEnvironment() {
    let name = TerminalRenderer.displayLinkVariable
    let original = getenv(name).map { String(cString: $0) }
    defer {
      if let original {
        setenv(name, original, 1)
      } else {
        unsetenv(name)
      }
    }
    setenv(name, "0", 1)
    TerminalRenderer.applyDisplayLink()
    #expect(ProcessInfo.processInfo.environment[name] == "0")
    unsetenv(name)
    TerminalRenderer.applyDisplayLink()
    #expect(ProcessInfo.processInfo.environment[name] == "1")
  }

  @Test func terminalsDoNotInheritTheDisplayLinkSwitch() throws {
    let suite = "local.tamok.test." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let home = FileManager.default.temporaryDirectory.appending(path: "tamok-renderer-" + UUID().uuidString)
    let local = LocalWorkspace(
      defaults: defaults, home: home,
      environment: ["PATH": "/usr/bin:/bin", TerminalRenderer.displayLinkVariable: "1", "ZMX_SESSION": "elsewhere"],
      zmxCandidates: []
    )
    #expect(local.environment["PATH"] == "/usr/bin:/bin")
    #expect(local.environment[TerminalRenderer.displayLinkVariable] == nil)
    #expect(local.environment["ZMX_SESSION"] == nil)
  }
}
