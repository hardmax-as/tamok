import CoreGraphics
import Foundation
@testable import Tamok
import Testing

/// The parameter logic behind the Fjellglass shaders: moods, the reeded glass, the lens and its easing.
@Suite(.timeLimit(.minutes(5)))
struct FjellglassTests {
  @Test func moodsFollowTheSystemTheme() {
    #expect(Fjellglass.Mood(.dark) == .polarnatt)
    #expect(Fjellglass.Mood(.light) == .daggry)
    #expect(Fjellglass.Mood.polarnatt.night == 1)
    #expect(Fjellglass.Mood.daggry.night == 0)
  }

  @Test func theWorstSceneLevelIsTheHardestForEachMoodsText() {
    // Light text at night: the brightest the scene gets. Dark text at dawn: the darkest.
    #expect(Fjellglass.Mood.polarnatt.worstSceneLevel == 0.75)
    #expect(Fjellglass.Mood.daggry.worstSceneLevel == 0.42)
  }

  @Test func sceneTimeStandsStillWithReduceMotion() {
    #expect(Fjellglass.sceneTime(elapsed: 0, reduceMotion: true) == 40)
    #expect(Fjellglass.sceneTime(elapsed: 12.5, reduceMotion: true) == 40)
    #expect(Fjellglass.sceneTime(elapsed: 12.5, reduceMotion: false) == 52.5)
  }

  @Test func pausedStopsContinuousRenderingIndependentlyOfReduceMotion() {
    #expect(!FjellglassParameters(kind: .backdrop, mood: .polarnatt).isStill)
    #expect(FjellglassParameters(kind: .backdrop, mood: .polarnatt, paused: true).isStill)
    #expect(FjellglassParameters(kind: .glass, mood: .daggry, reduceMotion: true, paused: false).isStill)
    #expect(FjellglassParameters(kind: .glass, mood: .daggry, reduceMotion: false, paused: true).isStill)
  }

  @Test(arguments: [(200.0, 4.5), (390.0, 5.0), (780.0, 10.0), (2000.0, 16.0)])
  func ribWidthFollowsTheReferenceClamp(width: Double, rib: Double) {
    #expect(abs(ReededGlass.ribWidth(forWidth: width) - rib) < 0.000_1)
  }

  @Test func lensRadiusFitsAFingertipAndACard() {
    #expect(ReededGlass.lensSigma(forWidth: 100) == 44)
    #expect(abs(ReededGlass.lensSigma(forWidth: 358) - 60.86) < 0.01)
    #expect(ReededGlass.lensSigma(forWidth: 2000) == 150)
  }

  /// The lens must not draw a vertical seam where the finger is: the rib phase it adds is continuous across
  /// the lens's vertical axis and changes by far less than a rib between neighbouring half points.
  @Test(arguments: [0.0, 20.0, -45.0])
  func lensLeavesNoVerticalSeam(dy: Double) {
    let sigma = 60.0
    var previous = ReededGlass.phaseShift(dx: -3 * sigma, dy: dy, sigma: sigma, strength: 1)
    var largestStep = 0.0
    for step in 1 ... 720 {
      let dx = -3 * sigma + Double(step) * 0.25
      let shift = ReededGlass.phaseShift(dx: dx, dy: dy, sigma: sigma, strength: 1)
      largestStep = max(largestStep, abs(shift - previous))
      previous = shift
    }
    #expect(largestStep < 0.005, "largest phase step \(largestStep) ribs per quarter point")
    let left = ReededGlass.phaseShift(dx: -0.001, dy: dy, sigma: sigma, strength: 1)
    let right = ReededGlass.phaseShift(dx: 0.001, dy: dy, sigma: sigma, strength: 1)
    #expect(abs(left - right) < 0.000_1)
  }

  @Test func theLensPartsTheRibsToBothSides() {
    let push = ReededGlass.phaseShift(dx: 30, dy: 0, sigma: 60, strength: 1)
    #expect(push > 0)
    #expect(abs(ReededGlass.phaseShift(dx: -30, dy: 0, sigma: 60, strength: 1) + push) < 1e-12)
  }

  @Test func theLensClearsTheFrostMostAtItsCentre() {
    #expect(abs(ReededGlass.clear(dx: 0, dy: 0, sigma: 60, strength: 1) - (1 - ReededGlass.clearing)) < 1e-12)
    #expect(ReededGlass.clear(dx: 30, dy: 0, sigma: 60, strength: 1) > 1 - ReededGlass.clearing)
    #expect(ReededGlass.clear(dx: 400, dy: 0, sigma: 60, strength: 1) > 0.999_9)
    #expect(ReededGlass.clear(dx: 0, dy: 0, sigma: 60, strength: 0) == 1)
  }

  @Test func theLensEasesInLikeTheReferencesFrames() {
    let start = Date(timeIntervalSinceReferenceDate: 1000)
    var lens = GlassLens()
    #expect(lens.strength(at: start) == 0)
    lens.touch(at: CGPoint(x: 40, y: 50), time: start)
    #expect(lens.center == CGPoint(x: 40, y: 50))
    // One 60 Hz frame of the reference's `on += (target − on) · 0.08`.
    #expect(abs(lens.strength(at: start.addingTimeInterval(1.0 / 60)) - 0.08) < 1e-9)
    #expect(abs(lens.strength(at: start.addingTimeInterval(1)) - (1 - pow(0.92, 60))) < 1e-9)
    #expect(lens.isSettled(at: start.addingTimeInterval(2)))
  }

  @Test func releasingFadesOutFromWhereTheLensWas() {
    let start = Date(timeIntervalSinceReferenceDate: 1000)
    var lens = GlassLens()
    lens.touch(at: .zero, time: start)
    let releasedAt = start.addingTimeInterval(0.2)
    let before = lens.strength(at: releasedAt)
    lens.release(time: releasedAt)
    #expect(abs(lens.strength(at: releasedAt) - before) < 1e-12, "no jump on release")
    #expect(lens.strength(at: releasedAt.addingTimeInterval(0.1)) < before)
    #expect(lens.isSettled(at: releasedAt.addingTimeInterval(2)))
    // Moving the finger while it is down does not restart the fade-in.
    var held = GlassLens()
    held.touch(at: .zero, time: start)
    held.touch(at: CGPoint(x: 10, y: 0), time: start.addingTimeInterval(0.5))
    #expect(abs(held.strength(at: start.addingTimeInterval(0.5)) - (1 - exp(-GlassLens.rate * 0.5))) < 1e-9)
  }

  @Test func theCursorBlinksEveryHalfPeriodAndStaysOnWithReduceMotion() {
    let on = Date(timeIntervalSinceReferenceDate: 11.2)
    let off = Date(timeIntervalSinceReferenceDate: 11.2 + BlinkingCursor.period * 0.5)
    #expect(BlinkingCursor.isVisible(at: on, reduceMotion: false))
    #expect(BlinkingCursor.isVisible(at: off, reduceMotion: false) == false)
    #expect(BlinkingCursor.isVisible(at: off, reduceMotion: true))
  }

  /// The uniform structs are copied byte for byte into the shaders' structs, which Metal lays out as 64 and
  /// 56 bytes.
  @Test func uniformLayoutsMatchTheShaders() {
    #expect(MemoryLayout<SceneUniforms>.stride == 64)
    #expect(MemoryLayout<SceneUniforms>.offset(of: \SceneUniforms.origin) == 16)
    #expect(MemoryLayout<SceneUniforms>.offset(of: \SceneUniforms.lift) == 52)
    #expect(MemoryLayout<GlassUniforms>.stride == 56)
    #expect(MemoryLayout<GlassUniforms>.offset(of: \GlassUniforms.time) == 24)
    #expect(MemoryLayout<GlassUniforms>.offset(of: \GlassUniforms.scale) == 48)
  }
}
