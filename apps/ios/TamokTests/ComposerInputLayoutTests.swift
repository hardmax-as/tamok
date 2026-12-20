import CoreGraphics
import Foundation
@testable import Tamok
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct ComposerInputLayoutTests {
  @Test func shortSingleLineDraftStaysInline() {
    let layout = ComposerInputLayout(forceStacked: false, singleLineHeight: 44, hasLeadingGlyphs: true)
    let result = layout.placement(for: .init(
      totalWidth: 360,
      leadingSize: CGSize(width: 140, height: 44),
      trailingSize: CGSize(width: 44, height: 44),
      inlineFieldSize: CGSize(width: 172, height: 44),
      stackedFieldSize: CGSize(width: 336, height: 44)
    ))
    #expect(!result.stacked)
    #expect(result.size.height == 44)
    #expect(result.leading.minX == 0)
    #expect(result.field.minX == 142)
    #expect(result.field.width == 172)
    #expect(result.trailing.maxX == 360)
  }

  @Test func wrappedMultiLineDraftSwitchesToFullWidthStackedAboveControls() {
    let layout = ComposerInputLayout(forceStacked: false, singleLineHeight: 44, hasLeadingGlyphs: true)
    let result = layout.placement(for: .init(
      totalWidth: 360,
      leadingSize: CGSize(width: 140, height: 44),
      trailingSize: CGSize(width: 88, height: 44),
      inlineFieldSize: CGSize(width: 128, height: 68),
      stackedFieldSize: CGSize(width: 336, height: 68),
      fieldAlignmentY: 56
    ))
    #expect(result.stacked)
    #expect(result.field == CGRect(x: 12, y: 0, width: 336, height: 68))
    #expect(result.leading == CGRect(x: 0, y: 68, width: 140, height: 44))
    #expect(result.trailing == CGRect(x: 272, y: 68, width: 88, height: 44))
    #expect(result.size == CGSize(width: 360, height: 112))
  }

  @Test func forceStackedForAccessibilityOrNewlineAlwaysStacks() {
    let layout = ComposerInputLayout(forceStacked: true, singleLineHeight: 44, hasLeadingGlyphs: true)
    let result = layout.placement(for: .init(
      totalWidth: 360,
      leadingSize: CGSize(width: 44, height: 44),
      trailingSize: CGSize(width: 44, height: 44),
      inlineFieldSize: CGSize(width: 268, height: 44),
      stackedFieldSize: CGSize(width: 336, height: 44)
    ))
    #expect(result.stacked)
    #expect(result.field.minY == 0)
    #expect(result.field.width == 336)
    #expect(result.leading.minY == 44)
    #expect(result.trailing.minY == 44)
  }

  @Test func narrowInlineSlotStacksBeforeSqueezingField() {
    let layout = ComposerInputLayout(forceStacked: false, singleLineHeight: 44, hasLeadingGlyphs: true)
    let stacked = layout.shouldStack(for: .init(
      totalWidth: 320,
      leadingSize: CGSize(width: 160, height: 44),
      trailingSize: CGSize(width: 88, height: 44),
      inlineFieldSize: CGSize(width: 68, height: 44),
      stackedFieldSize: CGSize(width: 296, height: 44)
    ))
    #expect(stacked)
  }

  @Test func twoLineWrappedDraftStacksCleanlyAtDefaultThreshold() {
    let layout = ComposerInputLayout(forceStacked: false, singleLineHeight: 44, hasLeadingGlyphs: true)
    let result = layout.placement(for: .init(
      totalWidth: 360,
      leadingSize: CGSize(width: 140, height: 44),
      trailingSize: CGSize(width: 44, height: 44),
      inlineFieldSize: CGSize(width: 172, height: 58),
      stackedFieldSize: CGSize(width: 336, height: 44)
    ))
    #expect(result.stacked)
    #expect(result.field == CGRect(x: 12, y: 0, width: 336, height: 44))
    #expect(result.leading.minY == 44)
    #expect(result.trailing.minY == 44)
  }

  @Test func nonFiniteAndNonPositiveProposalsProduceFiniteNonNegativeGeometry() {
    let layout = ComposerInputLayout(forceStacked: false, singleLineHeight: .nan, hasLeadingGlyphs: true)
    let inf = CGFloat.infinity
    let nan = CGFloat.nan
    let badWidths: [CGFloat] = [inf, -inf, nan, 0, -10]
    for badWidth in badWidths {
      #expect(ComposerInputLayout.sanitizedWidth(badWidth) == 360)
      let result = layout.placement(for: .init(
        totalWidth: badWidth,
        leadingSize: CGSize(width: inf, height: nan),
        trailingSize: CGSize(width: -4, height: inf),
        inlineFieldSize: CGSize(width: nan, height: -12),
        stackedFieldSize: CGSize(width: inf, height: nan),
        leadingAlignmentY: nan,
        fieldAlignmentY: inf,
        trailingAlignmentY: -inf
      ))
      #expect(result.size.width.isFinite && result.size.width >= 0)
      #expect(result.size.height.isFinite && result.size.height >= 0)
      for rect in [result.leading, result.field, result.trailing] {
        #expect(rect.minX.isFinite && rect.minY.isFinite)
        #expect(rect.width.isFinite && rect.width >= 0)
        #expect(rect.height.isFinite && rect.height >= 0)
      }
    }
  }

  @Test func cacheConsumesPlacementOnceWithinHalfPointAndInvalidatesCleanly() {
    let layout = ComposerInputLayout(forceStacked: false, singleLineHeight: 44, hasLeadingGlyphs: true)
    let expected = layout.placement(for: .init(
      totalWidth: 360,
      leadingSize: CGSize(width: 44, height: 44),
      trailingSize: CGSize(width: 88, height: 44),
      inlineFieldSize: CGSize(width: 224, height: 44),
      stackedFieldSize: CGSize(width: 336, height: 44)
    ))
    var cache = ComposerInputLayout.Cache()
    #expect(cache.takeReusablePlacement(for: 360) == nil)
    cache.store(width: .nan, placement: expected)
    #expect(cache.takeReusablePlacement(for: 360) == nil)

    // Consumes once at matching width and immediately invalidates so stale sizes cannot persist.
    cache.store(width: 360, placement: expected)
    #expect(cache.takeReusablePlacement(for: 360.4) == expected)
    #expect(cache.takeReusablePlacement(for: 360) == nil)

    // Mismatched or non-finite widths miss and clear the cached entry.
    cache.store(width: 360, placement: expected)
    #expect(cache.takeReusablePlacement(for: 361) == nil)
    #expect(cache.takeReusablePlacement(for: 360) == nil)

    cache.store(width: 360, placement: expected)
    #expect(cache.takeReusablePlacement(for: .infinity) == nil)
    #expect(cache.takeReusablePlacement(for: 360) == nil)

    cache.store(width: 360, placement: expected)
    cache.invalidate()
    #expect(cache.takeReusablePlacement(for: 360) == nil)
  }

  @Test func usageStripWorstLevelTracksHighestSeverity() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let normal = UsageWindow(
      id: "claude:session", agent: "claude", windowMinutes: 300, percentUsed: 40, resetsAt: now.addingTimeInterval(3600)
    )
    let warning = UsageWindow(
      id: "codex:weekly", agent: "codex", windowMinutes: 10080, percentUsed: 85, resetsAt: now.addingTimeInterval(3600)
    )
    let critical = UsageWindow(
      id: "gemini:5h", agent: "gemini", windowMinutes: 300, percentUsed: 98, resetsAt: now.addingTimeInterval(3600)
    )
    #expect(UsageStrip.worstLevel(limits: nil, now: now) == .normal)
    #expect(UsageStrip.worstLevel(limits: UsageLimits(windows: [normal], asOf: now), now: now) == .normal)
    #expect(UsageStrip.worstLevel(limits: UsageLimits(windows: [normal, warning], asOf: now), now: now) == .warning)
    #expect(
      UsageStrip.worstLevel(limits: UsageLimits(windows: [normal, warning, critical], asOf: now), now: now) == .critical
    )
  }

  @Test func offViewWidthEstimationDrivesSingleProbeStackingMonotonically() {
    #expect(ComposerInputLayout.estimatedSingleLineWidth(for: "", fontSize: 17) == 0)
    let shortWidth = ComposerInputLayout.estimatedSingleLineWidth(for: "Hi", fontSize: 17)
    let longText = "This is a continuous three-line message with no newlines that used to hang TextKit"
    let longWidth = ComposerInputLayout.estimatedSingleLineWidth(for: longText, fontSize: 17)
    #expect(shortWidth > 0 && shortWidth < 80)
    #expect(longWidth > 300)

    let shortLayout = ComposerInputLayout(
      forceStacked: false, singleLineHeight: 44, hasLeadingGlyphs: true, estimatedSingleLineWidth: shortWidth
    )
    #expect(!shortLayout.shouldStackBeforeProbingField(availableInlineWidth: 180))

    let longLayout = ComposerInputLayout(
      forceStacked: false, singleLineHeight: 44, hasLeadingGlyphs: true, estimatedSingleLineWidth: longWidth
    )
    #expect(longLayout.shouldStackBeforeProbingField(availableInlineWidth: 180))

    // Growing a draft character by character flips inline -> stacked at most once (zero oscillation).
    var stackedSeen = false
    var prefix = ""
    for char in longText {
      prefix.append(char)
      let width = ComposerInputLayout.estimatedSingleLineWidth(for: prefix, fontSize: 17)
      let layout = ComposerInputLayout(
        forceStacked: false, singleLineHeight: 44, hasLeadingGlyphs: true, estimatedSingleLineWidth: width
      )
      let stacked = layout.shouldStackBeforeProbingField(availableInlineWidth: 160)
      if stackedSeen {
        #expect(stacked, "once wrapped past inline width, further typing must stay stacked")
      }
      if stacked {
        stackedSeen = true
      }
    }
    #expect(stackedSeen)

    // Non-finite font size or text width sanitizes cleanly.
    let nanFontWidth = ComposerInputLayout.estimatedSingleLineWidth(for: "Hello", fontSize: .nan)
    #expect(nanFontWidth.isFinite && nanFontWidth > 0)
    let nanLayout = ComposerInputLayout(
      forceStacked: false, singleLineHeight: 44, hasLeadingGlyphs: true, estimatedSingleLineWidth: .nan
    )
    #expect(!nanLayout.shouldStackBeforeProbingField(availableInlineWidth: 180))
  }
}
