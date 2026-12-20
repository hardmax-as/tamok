import AppKit
import QuartzCore
import SwiftUI

/// Policy gating working-agent animations so occluded, backgrounded, or Reduce Motion windows stay at zero wakeups.
enum WorkingPulsePolicy {
  nonisolated static let preferredFrameRate: Float = 12

  static func shouldAnimate(
    isWorking: Bool,
    reduceMotion: Bool,
    controlActiveState: ControlActiveState,
    scenePhase: ScenePhase
  ) -> Bool {
    isWorking && WorkspaceCursorBlink.shouldBlink(
      reduceMotion: reduceMotion,
      controlActiveState: controlActiveState,
      scenePhase: scenePhase
    )
  }
}

/// CoreAnimation-backed aurora halo ring around a working agent icon.
/// Animates `CALayer.opacity` out-of-process at 12 Hz (`CAFrameRateRange`) instead of driving SwiftUI
/// `.repeatForever` transactions on the main thread at 120 Hz.
struct PulsingAuroraRing: NSViewRepresentable {
  let cornerRadius: CGFloat
  let animate: Bool

  func makeNSView(context _: Context) -> RingLayerView {
    let view = RingLayerView()
    view.configure(cornerRadius: cornerRadius, animate: animate)
    return view
  }

  func updateNSView(_ view: RingLayerView, context _: Context) {
    view.configure(cornerRadius: cornerRadius, animate: animate)
  }

  final class RingLayerView: NSView {
    static let animationKey = "tamok.working.auroraPulse"
    private var currentCornerRadius: CGFloat = 4
    private var wantsAnimation = false

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      wantsLayer = true
      layer?.borderWidth = 1.25
      layer?.cornerCurve = .continuous
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
      nil
    }

    override func hitTest(_: NSPoint) -> NSView? {
      nil
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      applyBorderColor()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if newWindow == nil {
        layer?.removeAnimation(forKey: Self.animationKey)
      }
      super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      applyBorderColor()
      syncAnimation()
    }

    func configure(cornerRadius: CGFloat, animate: Bool) {
      currentCornerRadius = cornerRadius
      wantsAnimation = animate
      layer?.cornerRadius = cornerRadius
      applyBorderColor()
      syncAnimation()
    }

    private func applyBorderColor() {
      guard let layer else { return }
      let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      let color = isDark
        ? NSColor(srgbRed: 0x59 / 255, green: 0xE3 / 255, blue: 0xA7 / 255, alpha: 1)
        : NSColor(srgbRed: 0x1B / 255, green: 0x77 / 255, blue: 0x52 / 255, alpha: 1)
      layer.borderColor = color.cgColor
    }

    private func syncAnimation() {
      guard let layer else { return }
      let shouldRun = wantsAnimation && window != nil
      if shouldRun {
        layer.opacity = 0.85
        if layer.animation(forKey: Self.animationKey) == nil {
          let pulse = CABasicAnimation(keyPath: "opacity")
          pulse.fromValue = Float(0.24)
          pulse.toValue = Float(0.88)
          pulse.duration = 1.35
          pulse.autoreverses = true
          pulse.repeatCount = .infinity
          pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
          pulse.preferredFrameRateRange = CAFrameRateRange(
            minimum: 10,
            maximum: 15,
            preferred: WorkingPulsePolicy.preferredFrameRate
          )
          layer.add(pulse, forKey: Self.animationKey)
        }
      } else {
        layer.removeAnimation(forKey: Self.animationKey)
        layer.opacity = 0.72
      }
    }
  }
}
