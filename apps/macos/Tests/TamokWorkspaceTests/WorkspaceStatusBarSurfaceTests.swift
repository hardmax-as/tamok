import AppKit
import SwiftUI
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct WorkspaceStatusBarSurfaceTests {
  @Test func tamokdalenFlatStatusBarIsDistinctFromDarkModeAndHarmonizesWithSidebarCorner() throws {
    _ = NSApplication.shared
    func sampleBar(_ backdrop: WorkspaceBackdrop, x: Int, reduceTransparency: Bool = false) throws -> NSColor {
      let surface = ZStack(alignment: .top) {
        WorkspaceChrome.statusBarSurface(
          backdrop: backdrop, style: .subtleStep, barStyle: .hairlineFlat, reduceTransparency: reduceTransparency
        )
        WorkspaceChrome.statusBarHairline(for: backdrop, reduceTransparency: reduceTransparency)
      }
      .frame(width: 240, height: 28)
      let renderer = ImageRenderer(content: surface)
      renderer.scale = 1
      let image = try #require(renderer.cgImage)
      let bitmap = NSBitmapImageRep(cgImage: image)
      return try #require(bitmap.colorAt(x: x, y: 14)?.usingColorSpace(.sRGB))
    }

    func sampleSidebarBottom(_ backdrop: WorkspaceBackdrop) throws -> NSColor {
      let sidebar = ZStack {
        Color.clear.glassEffect(.regular, in: Rectangle())
        WorkspaceChrome.sidebarSurface(
          backdrop: backdrop, style: .subtleStep, reduceTransparency: false
        )
      }
      .frame(width: 240, height: 240)
      let renderer = ImageRenderer(content: sidebar)
      renderer.scale = 1
      let image = try #require(renderer.cgImage)
      let bitmap = NSBitmapImageRep(cgImage: image)
      return try #require(bitmap.colorAt(x: 4, y: 236)?.usingColorSpace(.sRGB))
    }

    let tamokdalen = try sampleBar(.tamokdalen, x: 180)
    let dark = try sampleBar(.dark, x: 180)
    // Tamokdalen fjord-night bar keeps a distinct fjord-blue chroma shift compared to neutral charcoal Dark.
    #expect(tamokdalen.blueComponent - tamokdalen.redComponent > 0.06)
    #expect(abs(dark.blueComponent - dark.redComponent) < 0.04)

    // Leading edge of the bottom bar matches the bottom-left edge of the sidebar closely across all backdrops.
    for backdrop in WorkspaceBackdrop.allCases {
      let barLeft = try sampleBar(backdrop, x: 4)
      let sidebarBottom = try sampleSidebarBottom(backdrop)
      #expect(abs(barLeft.redComponent - sidebarBottom.redComponent) < 0.04)
      #expect(abs(barLeft.greenComponent - sidebarBottom.greenComponent) < 0.04)
      #expect(abs(barLeft.blueComponent - sidebarBottom.blueComponent) < 0.04)
      #expect(abs(barLeft.alphaComponent - sidebarBottom.alphaComponent) < 0.05)
    }

    // Solid accessibility mode remains opaque and distinct in Tamokdalen.
    let solidTamokdalen = try sampleBar(.tamokdalen, x: 180, reduceTransparency: true)
    #expect(solidTamokdalen.alphaComponent > 0.99)
    #expect(solidTamokdalen.blueComponent - solidTamokdalen.redComponent > 0.06)
  }

  @Test func workingPulseOffloadsToCoreAnimationAndPausesWhenInactiveOrDetached() throws {
    _ = NSApplication.shared
    #expect(WorkingPulsePolicy.shouldAnimate(
      isWorking: true, reduceMotion: false, controlActiveState: .key, scenePhase: .active
    ))
    #expect(!WorkingPulsePolicy.shouldAnimate(
      isWorking: false, reduceMotion: false, controlActiveState: .key, scenePhase: .active
    ))
    #expect(!WorkingPulsePolicy.shouldAnimate(
      isWorking: true, reduceMotion: true, controlActiveState: .key, scenePhase: .active
    ))
    #expect(!WorkingPulsePolicy.shouldAnimate(
      isWorking: true, reduceMotion: false, controlActiveState: .inactive, scenePhase: .active
    ))
    #expect(!WorkingPulsePolicy.shouldAnimate(
      isWorking: true, reduceMotion: false, controlActiveState: .key, scenePhase: .background
    ))

    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 120, height: 120),
      styleMask: [.titled],
      backing: .buffered,
      defer: false
    )
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let ring = PulsingAuroraRing.RingLayerView(frame: NSRect(x: 0, y: 0, width: 18, height: 18))
    window.contentView?.addSubview(ring)
    ring.configure(cornerRadius: 4, animate: true)

    let layer = try #require(ring.layer)
    let anim = try #require(layer.animation(forKey: PulsingAuroraRing.RingLayerView.animationKey) as? CABasicAnimation)
    #expect(anim.keyPath == "opacity")
    #expect(anim.preferredFrameRateRange.preferred == WorkingPulsePolicy.preferredFrameRate)

    ring.configure(cornerRadius: 4, animate: false)
    #expect(layer.animation(forKey: PulsingAuroraRing.RingLayerView.animationKey) == nil)

    ring.configure(cornerRadius: 4, animate: true)
    #expect(layer.animation(forKey: PulsingAuroraRing.RingLayerView.animationKey) != nil)
    ring.removeFromSuperview()
    #expect(layer.animation(forKey: PulsingAuroraRing.RingLayerView.animationKey) == nil)
  }
}
