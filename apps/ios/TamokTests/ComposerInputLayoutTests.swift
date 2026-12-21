import SwiftUI
@testable import Tamok
import TamokProtocol
import Testing
import UIKit

@Suite(.timeLimit(.minutes(5)))
struct ComposerInputLayoutTests {
  private let glyph = CGSize(width: 44, height: 44)

  private func placement(
    _ layout: ComposerInputLayout, field: CGFloat = 44, total: CGFloat = 360
  ) -> ComposerInputLayout.Placement {
    let buttons = CGSize(width: ComposerInputLayout.buttonsWidth, height: 44)
    let model = CGSize(width: min(120, layout.modelWidth(total: total, attach: 44)), height: 44)
    return layout.placement(total: total, field: field, attach: glyph, model: model, buttons: buttons)
  }

  /// The heights of an empty draft or one line, two lines and six lines, with the agent idle and working (Stop shows).
  @Test func whileWritingOnlyTheFieldsHeightChanges() {
    let first = placement(ComposerInputLayout(expanded: true))
    #expect(first.field == CGRect(x: 12, y: 0, width: 336, height: 44))
    for height: CGFloat in [44, 67, 159] {
      for compactButtons: CGFloat in [44, 88] {
        let next = placement(ComposerInputLayout(expanded: true, compactButtonsWidth: compactButtons), field: height)
        #expect(next.field == CGRect(x: 12, y: 0, width: 336, height: height))
        // Measured from the bottom edge, which stays on the keyboard.
        for part in [\ComposerInputLayout.Placement.attach, \.model, \.buttons] {
          #expect(next[keyPath: part].offsetBy(dx: 0, dy: -next.size.height) == first[keyPath: part].offsetBy(
            dx: 0, dy: -first.size.height
          ))
        }
      }
    }
  }

  @Test func theModelNeverReachesAPlaceForAButton() {
    #expect(ComposerInputLayout(expanded: true).modelWidth(total: 320, attach: 44) == 144)
    #expect(ComposerInputLayout(expanded: true, compactButtonsWidth: 88).modelWidth(total: 320, attach: 44) == 144)
  }

  @Test func openingTheComposerMovesNoButtonSideways() {
    let compact = placement(ComposerInputLayout(expanded: false, placeholderWidth: 150))
    let expanded = placement(ComposerInputLayout(expanded: true))
    #expect(compact.buttons.minX == expanded.buttons.minX && compact.buttons.width == expanded.buttons.width)
    #expect(compact.attach.minX == expanded.attach.minX && compact.model.minX == expanded.model.minX)
  }

  @Test func compactGivesThePlaceholderItsWidthBeforeTheModel() {
    for buttons: CGFloat in [44, 88] {
      let result = placement(ComposerInputLayout(
        expanded: false, placeholderWidth: 150, compactButtonsWidth: buttons
      ))
      #expect(result.size.height == 44)
      #expect(result.field.width >= 150)
      #expect(result.model.minX == result.attach.maxX && result.field.minX >= result.model.maxX)
      #expect(result.buttons.maxX == 360 && result.field.maxX <= 360 - buttons)
    }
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

  /// On a 3x screen, where the 2x snapshots cannot tell: with room for it, the closed composer draws the model's name
  /// just as the open one does, instead of leaving a gap where it was measured.
  @Test(arguments: ["claude-sonnet-4-6", "claude-opus-4-6", "claude-haiku-4-5"])
  func theClosedComposerDrawsTheNameItMadeRoomFor(name: String) throws {
    var session = try #require(ComposerSnapshotTests.model(.attachments).session)
    session.model = SessionModel(name: name)
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    #expect(scene.screen.scale == 3)
    let images = [true, false].map { compact in
      let window = UIWindow(windowScene: scene)
      window.frame = CGRect(x: 0, y: 0, width: 300, height: 60)
      window.windowLevel = .alert
      window.rootViewController = UIHostingController(rootView: ModelPickerChip(session: session, compact: compact) {})
      window.isHidden = false
      window.layoutIfNeeded()
      defer { window.isHidden = true }
      return UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
        window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
      }.pngData()
    }
    #expect(images[0] != nil && images[0] == images[1])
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
