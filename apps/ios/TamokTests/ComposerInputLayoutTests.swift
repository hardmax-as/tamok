import SwiftUI
@testable import Tamok
import TamokProtocol
import Testing
import UIKit

@Suite(.timeLimit(.minutes(5)))
struct ComposerInputLayoutTests {
  private let glyph = CGSize(width: 44, height: 44)

  private func placement(
    _ layout: ComposerInputLayout, field: CGFloat = 44, buttons: Int = 1, total: CGFloat = 360
  ) -> ComposerInputLayout.Placement {
    let buttons = CGSize(width: 44 * CGFloat(buttons), height: 44)
    let model = CGSize(width: min(120, layout.modelWidth(total: total, attach: 44, buttons: buttons.width)), height: 44)
    return layout.placement(total: total, field: field, attach: glyph, model: model, buttons: buttons)
  }

  /// The heights of an empty draft, one word, one full line and six lines, with the agent idle (keyboard button and
  /// Send) and working (Stop as well).
  @Test func whileWritingOnlyTheFieldsHeightChanges() {
    let layout = ComposerInputLayout(expanded: true)
    let first = placement(layout, field: 44, buttons: 2)
    #expect(first.field == CGRect(x: 12, y: 0, width: 336, height: 44))
    for height: CGFloat in [44, 67, 159] {
      for buttons in [2, 3] {
        let next = placement(layout, field: height, buttons: buttons)
        #expect(next.field.minX == first.field.minX && next.field.width == first.field.width)
        #expect(next.field.height == height)
        // Measured from the bottom edge, which stays on the keyboard.
        #expect(next.attach.offsetBy(dx: 0, dy: -next.size.height) == first.attach.offsetBy(
          dx: 0, dy: -first.size.height
        ))
        #expect(next.model.offsetBy(dx: 0, dy: -next.size.height) == first.model.offsetBy(
          dx: 0, dy: -first.size.height
        ))
        #expect(next.buttons.maxX == 360 && next.size.height - next.buttons.maxY == 0)
      }
    }
  }

  @Test func theModelNeverReachesAPlaceForAButton() {
    let layout = ComposerInputLayout(expanded: true)
    for buttons: CGFloat in [44, 88, 132] {
      #expect(layout.modelWidth(total: 320, attach: 44, buttons: buttons) == 144)
    }
  }

  @Test func compactGivesThePlaceholderItsWidthBeforeTheModel() {
    let layout = ComposerInputLayout(expanded: false, placeholderWidth: 150)
    let result = placement(layout, buttons: 2)
    #expect(result.size.height == 44)
    #expect(result.field.width >= 150)
    #expect(result.model.minX == result.attach.maxX && result.field.minX >= result.model.maxX)
    #expect(result.buttons.maxX == 360 && result.field.maxX <= result.buttons.minX)
  }

  @Test func accessibilitySizesGiveTheModelItsOwnRow() {
    let layout = ComposerInputLayout(expanded: true, modelOnOwnRow: true)
    let result = layout.placement(
      total: 360, field: 100, attach: glyph, model: CGSize(width: 300, height: 80), buttons: CGSize(
        width: 132,
        height: 44
      )
    )
    #expect(result.model.minY == 100 && result.attach.minY == 180 && result.buttons.minY == 180)
    #expect(result.size.height == 224)
  }

  @Test func theLayoutFollowsFocusAndContentOnly() {
    func writing(_ focused: Bool, _ draft: String, _ attachments: Bool) -> Bool {
      ComposerView.isWriting(focused: focused, draft: draft, hasAttachments: attachments)
    }
    #expect(!writing(false, "", false))
    #expect(writing(true, "", false), "focus opens the composer")
    #expect(writing(false, "Draft", false), "a draft keeps it open without focus")
    #expect(writing(false, "", true), "so does a file")
  }

  /// The live text view in the real composer: the column the text wraps in is the same for every draft, and Stop
  /// coming or going does not change it.
  @Test func theTextColumnIsTheSameForEveryDraft() throws {
    var columns: Set<CGRect> = []
    for state in [ComposerSnapshotTests.Case.empty, .working] {
      for draft in ["A", "One word more", String(repeating: "wide words ", count: 4), "1\n2\n3\n4\n5\n6"] {
        let model = ComposerSnapshotTests.model(state)
        model.draft = draft
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 400))
        window.rootViewController = UIHostingController(rootView: ComposerSnapshotTests.scene(model))
        window.isHidden = false
        window.layoutIfNeeded()
        let text = try #require(Self.textView(in: window), "the vertical TextField is a UITextView")
        let frame = text.convert(text.bounds, to: window)
        columns.insert(CGRect(x: frame.minX.rounded(), y: 0, width: frame.width.rounded(), height: 0))
        window.isHidden = true
      }
    }
    #expect(columns.count == 1, "\(columns)")
  }

  private static func textView(in view: UIView) -> UITextView? {
    (view as? UITextView) ?? view.subviews.lazy.compactMap { textView(in: $0) }.first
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
}
