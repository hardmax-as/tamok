import CoreGraphics
import Foundation
import SwiftUI

/// The Fjellglass design system's numbers (docs/STACK.md, "Visual design"): two moods that follow the system
/// theme, the bounds the Tamokdalen scene is clamped to, and the reeded-glass parameters handed to
/// `Fjellglass.metal`. Everything the shaders need comes from here as an argument, so the logic is tested in
/// Swift (`FjellglassTests`) and the contrast of text over the scene has a known worst case
/// (`PaletteContrastTests`).
nonisolated enum Fjellglass {
  /// Polarnatt (polar night, dark mode) and Daggry (dawn, light mode).
  nonisolated enum Mood: String, CaseIterable, Sendable {
    case polarnatt
    case daggry

    init(_ scheme: ColorScheme) {
      self = scheme == .dark ? .polarnatt : .daggry
    }

    /// The scene shader's `night` uniform: aurora over a dark valley, or a dawn sky.
    var night: Float {
      self == .polarnatt ? 1 : 0
    }

    /// Every colour channel of the scene (backdrop and glass) is clamped to this range in the shader. At night
    /// nothing is brighter than 75 % grey, at dawn nothing darker than 42 %, so text over it has a worst case.
    var sceneRange: ClosedRange<Double> {
      switch self {
      case .polarnatt: 0 ... 0.75
      case .daggry: 0.42 ... 1
      }
    }

    /// The scene value that is hardest for this mood's text: the brightest at night (light text), the darkest
    /// at dawn (dark text).
    var worstSceneLevel: Double {
      self == .polarnatt ? sceneRange.upperBound : sceneRange.lowerBound
    }
  }

  /// How much of the page colour is washed over the backdrop behind the large title.
  static let backdropWash = 0.45
  /// Glass surfaces that carry text over the backdrop (rows, the connection pill) put the card colour under
  /// their text at this opacity, so the text keeps AA whatever the scene shows through.
  static let surfaceFill = 0.86
  /// The height of the Tamokdalen backdrop at the top of the inbox, in points from the top of the screen.
  static let backdropHeight: CGFloat = 330
  /// Moves the horizon up in the scene (the reference's `lift`), so the band shows sky behind the title.
  static let sceneLift: Float = 0.1
  /// The glass card's own valley: aurora in its top quarter, ridges across its lower half.
  static let glassLift: Float = 0
  /// The scene time the reference starts at, and where it stays with Reduce Motion.
  static let staticTime: Double = 40

  /// Seconds of scene time for a moment: frozen at `staticTime` with Reduce Motion, otherwise running.
  static func sceneTime(elapsed: TimeInterval, reduceMotion: Bool) -> Float {
    Float(reduceMotion ? staticTime : staticTime + elapsed.truncatingRemainder(dividingBy: 3600))
  }
}

/// The reeded glass (the reference's `GLASS_FS`): vertical ribs that refract the scene, and a round lens
/// under the finger that bends the ribs aside and clears the frost.
nonisolated enum ReededGlass {
  /// The rib width in points for a glass this wide: the reference's `clamp(width / 78, 4.5, 16)`.
  static func ribWidth(forWidth width: CGFloat) -> CGFloat {
    min(16, max(4.5, width / 78))
  }

  /// The lens radius (Gaussian sigma) in points. The reference's 150 pt suits a full screen; a card gets
  /// about a sixth of its width, never below 44 pt (a fingertip) or above 150.
  static func lensSigma(forWidth width: CGFloat) -> CGFloat {
    min(150, max(44, width * 0.17))
  }

  /// How far the lens bends the ribs aside, in ribs per sigma at its edge.
  static let bend = 0.9
  /// How much of the refraction and frost the lens clears at its centre.
  static let clearing = 0.78

  /// The lens weight at an offset from its centre: a Gaussian, 1 at the centre, smooth everywhere.
  static func weight(dx: Double, dy: Double, sigma: Double, strength: Double) -> Double {
    exp(-(dx * dx + dy * dy) / (2 * sigma * sigma)) * strength
  }

  /// The shift the lens adds to the rib phase (`u` in the shader). It is `bend · g · dx/σ`: zero on the
  /// lens's vertical axis and continuous across it, so the lens leaves no vertical seam where `dx` changes
  /// sign. The ribs part to both sides like water around a fingertip.
  static func phaseShift(dx: Double, dy: Double, sigma: Double, strength: Double) -> Double {
    bend * weight(dx: dx, dy: dy, sigma: sigma, strength: strength) * (dx / sigma)
  }

  /// How much refraction and frost remain (1 = full frost, 1 − `clearing` at the lens centre).
  static func clear(dx: Double, dy: Double, sigma: Double, strength: Double) -> Double {
    1 - clearing * weight(dx: dx, dy: dy, sigma: sigma, strength: strength)
  }
}

/// The lens under the finger: where it is and how strongly it shows. It eases in and out like the reference's
/// `on += (target − on) · 0.08` per 60 Hz frame, written in closed form so it is the same at any frame rate.
nonisolated struct GlassLens: Equatable, Sendable {
  /// Per second: −ln(1 − 0.08) · 60.
  static let rate = -log(1 - 0.08) * 60

  private(set) var center: CGPoint = .zero
  private var from = 0.0
  private var target = 0.0
  private var since = Date.distantPast

  /// The finger touched or moved; the lens follows it and fades in.
  mutating func touch(at point: CGPoint, time: Date) {
    center = point
    guard target != 1 else {
      return
    }
    from = strength(at: time)
    target = 1
    since = time
  }

  /// The finger lifted; the lens stays where it was and fades out.
  mutating func release(time: Date) {
    guard target != 0 else {
      return
    }
    from = strength(at: time)
    target = 0
    since = time
  }

  /// 0 (no lens) to 1 (a full lens), continuous through touches and releases.
  func strength(at time: Date) -> Double {
    let elapsed = max(0, time.timeIntervalSince(since))
    return target + (from - target) * exp(-Self.rate * elapsed)
  }

  /// True once the lens has faded in or out completely, so a static glass can stop redrawing.
  func isSettled(at time: Date) -> Bool {
    abs(strength(at: time) - target) < 0.002
  }
}
