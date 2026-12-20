import AppKit
import Metal
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(2)))
struct TerminalSwitchPerformanceTests {
  @Test func deferredDrawableReleaseKeepsDrawablesDuringRapidSwitchesThenReclaimsAtIdle() async throws {
    _ = NSApplication.shared
    try #require(MTLCreateSystemDefaultDevice() != nil, "this Mac has no Metal device")
    let warmth = TerminalWarmth(capacity: 1)
    let first = LocalTerminal()
    let second = LocalTerminal()
    for tab in [first, second] {
      tab.warmth = warmth
      tab.prefersMetal = true
      tab.drawableReleaseDelay = .milliseconds(80)
    }
    let window = FixtureKeyboardWindow()
    window.contentView = first
    let full = try #require(HiddenDrawables.layer(of: first.renderer)?.drawableSize)
    #expect(full.width > 1 && full.height > 1)

    window.contentView = second
    #expect(HiddenDrawables.layer(of: first.renderer)?.drawableSize == full)
    #expect(first.hiddenDrawables.saved == nil)

    window.contentView = first
    try? await Task.sleep(for: .milliseconds(120))
    #expect(HiddenDrawables.layer(of: first.renderer)?.drawableSize == full)
    #expect(first.hiddenDrawables.saved == nil)

    window.contentView = second
    try? await Task.sleep(for: .milliseconds(150))
    #expect(HiddenDrawables.layer(of: first.renderer)?.drawableSize == CGSize(width: 1, height: 1))
    #expect(first.hiddenDrawables.saved == full)

    window.contentView = first
    #expect(HiddenDrawables.layer(of: first.renderer)?.drawableSize == full)
    #expect(first.hiddenDrawables.saved == nil)
  }

  @Test func hiddenWarmTerminalReclaimsDrawablesEvenAfterDelayedLayoutGrowth() async throws {
    _ = NSApplication.shared
    try #require(MTLCreateSystemDefaultDevice() != nil, "this Mac has no Metal device")
    let warmth = TerminalWarmth(capacity: 1)
    let first = LocalTerminal()
    let second = LocalTerminal()
    for tab in [first, second] {
      tab.warmth = warmth
      tab.prefersMetal = true
      tab.drawableReleaseDelay = .milliseconds(50)
    }
    let window = FixtureKeyboardWindow()
    window.contentView = first
    let full = try #require(HiddenDrawables.layer(of: first.renderer)?.drawableSize)
    #expect(full.width > 1 && full.height > 1)

    window.contentView = second
    try? await Task.sleep(for: .milliseconds(100))
    #expect(HiddenDrawables.layer(of: first.renderer)?.drawableSize == CGSize(width: 1, height: 1))

    // Simulate SwiftTerm Metal layout restoring full drawableSize while the warm terminal is hidden.
    HiddenDrawables.layer(of: first.renderer)?.drawableSize = full
    first.dataReceived(slice: Array("late frame".utf8)[...])
    try? await Task.sleep(for: .milliseconds(120))
    #expect(HiddenDrawables.layer(of: first.renderer)?.drawableSize == CGSize(width: 1, height: 1))
    #expect(first.hiddenDrawables.saved == full)
  }

  @Test func warmHiddenTerminalRestoresCurrentResizedBoundsInsteadOfStaleFullSize() throws {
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
    let container = LocalTerminalContainerView(frame: NSRect(x: 0, y: 0, width: 1000, height: 600))
    window.contentView = container
    window.setContentSize(NSSize(width: 1000, height: 600))
    container.show(first)
    let wideSize = try #require(HiddenDrawables.layer(of: first.renderer)?.drawableSize)
    #expect(wideSize.width > 500)

    // Hide `first`, reclaiming its drawables, then resize the window to half width (split screen).
    container.show(second)
    #expect(HiddenDrawables.layer(of: first.renderer)?.drawableSize == CGSize(width: 1, height: 1))
    window.setContentSize(NSSize(width: 480, height: 600))
    container.frame = NSRect(x: 0, y: 0, width: 480, height: 600)

    // Returning `first` into the narrower container must restore to the new narrow width, never the stale wide size.
    container.show(first)
    let restoredSize = try #require(HiddenDrawables.layer(of: first.renderer)?.drawableSize)
    let expectedWidth = (480.0 * window.backingScaleFactor).rounded()
    #expect(abs(restoredSize.width - expectedWidth) <= 2)
    #expect(restoredSize.width < wideSize.width)
  }

  @Test func terminalContainerViewSwapsTerminalsInPlace() {
    _ = NSApplication.shared
    let container = LocalTerminalContainerView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
    let first = LocalTerminal()
    let second = LocalTerminal()
    container.show(first)
    #expect(container.current === first)
    #expect(first.superview === container)
    #expect(first.frame == container.bounds)

    container.show(second)
    #expect(container.current === second)
    #expect(first.superview == nil)
    #expect(second.superview === container)
    #expect(second.frame == container.bounds)
  }
}
