import SwiftUI
@testable import Tamok
import Testing
import UIKit

/// Selectable chat text (`SelectableTextView`, a read-only `UITextView`) follows the Dynamic Type size SwiftUI gives
/// it, including `.dynamicTypeSize(...)` clamps and the snapshot harness, exactly like the SwiftUI text around it, and
/// keeps following it when the size changes while the view is on screen. Before the fix the fonts were scaled for the
/// app's content size category, and UIKit only rescaled them when the view's traits later changed, so a view that
/// started at another size kept the app's.
@MainActor
@Suite(.timeLimit(.minutes(5)), .serialized)
struct SelectableTextDynamicTypeTests {
  nonisolated static let sizes: [DynamicTypeSize] = [.xSmall, .large, .xxLarge, .accessibility3, .accessibility5]

  @Test(arguments: sizes)
  func plainTextFollowsTheEnvironment(size: DynamicTypeSize) throws {
    let mounted = Mounted(SelectableTextView(plain: "Run the parser tests again", style: .body, size: 17), size: size)
    let view = try #require(mounted.textView)
    try Self.expectSize(of: "parser", in: view, base: 17, style: .body, at: size)
  }

  @Test(arguments: sizes)
  func markdownTextAndInlineCodeFollowTheEnvironment(size: DynamicTypeSize) throws {
    let markdown = try AttributedString(markdown: "Keep **the** trailing `comma` here")
    let mounted = Mounted(SelectableTextView(markdown: markdown, style: .body, size: 17), size: size)
    let view = try #require(mounted.textView)
    try Self.expectSize(of: "Keep", in: view, base: 17, style: .body, at: size)
    try Self.expectSize(of: "the", in: view, base: 17, style: .body, at: size)
    try Self.expectSize(of: "comma", in: view, base: 15.5, style: .body, at: size)
  }

  @Test(arguments: sizes)
  func codeBlockTextFollowsTheEnvironment(size: DynamicTypeSize) throws {
    let mounted = Mounted(SelectableTextView(code: AttributedString("let x = 1")), size: size)
    let view = try #require(mounted.textView)
    try Self.expectSize(of: "let", in: view, base: 13, style: .footnote, at: size)
  }

  /// A change of SwiftUI's Dynamic Type size while the view is on screen (a clamp that changes, or the system Text
  /// Size reaching SwiftUI) restyles the same text view in the same update, and the bubble grows with it.
  @Test func aLiveSizeChangeRescalesTheSameTextView() throws {
    let text = SelectableTextView(plain: "Then update the changelog", style: .body, size: 17, expandsWidth: false)
    let mounted = Mounted(text, size: .large)
    let before = try #require(mounted.textView)
    let smallHeight = mounted.fittedHeight
    try Self.expectSize(of: "update", in: before, base: 17, style: .body, at: .large)

    mounted.update(text, size: .accessibility3)
    let after = try #require(mounted.textView)
    #expect(after === before)
    try Self.expectSize(of: "update", in: after, base: 17, style: .body, at: .accessibility3)
    #expect(mounted.fittedHeight > smallHeight * 1.5)

    mounted.update(text, size: .large)
    try Self.expectSize(of: "update", in: after, base: 17, style: .body, at: .large)
    #expect(abs(mounted.fittedHeight - smallHeight) < 0.5)
  }

  /// A `.dynamicTypeSize(...)` clamp on an ancestor caps the selectable text like it caps SwiftUI text, although the
  /// trait collection above it still says accessibility3.
  @Test func anAncestorClampCapsTheText() throws {
    let clamped = SelectableTextView(plain: "Clamped reply", style: .body, size: 17)
      .dynamicTypeSize(...DynamicTypeSize.xLarge)
    let mounted = Mounted(clamped, size: .accessibility3)
    let view = try #require(mounted.textView)
    try Self.expectSize(of: "Clamped", in: view, base: 17, style: .body, at: .xLarge)
  }

  // MARK: - Helpers

  static func traits(_ size: DynamicTypeSize) -> UITraitCollection {
    UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
  }

  /// Expects `word` in `view` at the point size UIKit's scaled fonts give `base` for `style` at `size`.
  static func expectSize(
    of word: String,
    in view: UITextView,
    base: CGFloat,
    style: UIFont.TextStyle,
    at size: DynamicTypeSize,
    sourceLocation: SourceLocation = #_sourceLocation
  ) throws {
    let actual = try pointSize(of: word, in: view)
    let metrics = UIFontMetrics(forTextStyle: style)
    let wanted = metrics.scaledFont(for: .systemFont(ofSize: base), compatibleWith: traits(size)).pointSize
    #expect(abs(actual - wanted) < 0.01, "\(word) at \(size)", sourceLocation: sourceLocation)
  }

  static func pointSize(of word: String, in view: UITextView) throws -> CGFloat {
    let text = try #require(view.attributedText)
    let range = (text.string as NSString).range(of: word)
    try #require(range.location != NSNotFound, "\(word) is in \(text.string)")
    let font = try #require(text.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont)
    return font.pointSize
  }

  /// Hosts a SwiftUI view the way `TamokSnapshot` (swift-snapshot-testing) does: a hosting controller inside a
  /// parent view controller that overrides its traits, in a 390 pt wide window without a scene, after one layout pass.
  @MainActor final class Mounted {
    let host: UIHostingController<AnyView>
    let parent = UIViewController()
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 2000))

    init(_ content: some View, size: DynamicTypeSize) {
      host = UIHostingController(rootView: Self.root(content, size: size))
      host.view.frame = window.bounds
      parent.view.frame = window.bounds
      parent.view.addSubview(host.view)
      parent.addChild(host)
      parent.setOverrideTraitCollection(SelectableTextDynamicTypeTests.traits(size), forChild: host)
      host.didMove(toParent: parent)
      window.rootViewController = parent
      window.isHidden = false
      parent.beginAppearanceTransition(true, animated: false)
      parent.endAppearanceTransition()
      settle()
    }

    isolated deinit {
      window.isHidden = true
    }

    /// Changes only SwiftUI's environment; the parent's trait override stays as it was mounted.
    func update(_ content: some View, size: DynamicTypeSize) {
      host.rootView = Self.root(content, size: size)
      settle()
    }

    /// One layout pass and no run loop turn, like the snapshot harness: the first frame must already be right.
    private func settle() {
      host.view.setNeedsLayout()
      parent.view.layoutIfNeeded()
    }

    var textView: ReadOnlySelectableTextView? {
      textViews.first
    }

    var textViews: [ReadOnlySelectableTextView] {
      Self.find(in: host.view)
    }

    var fittedHeight: CGFloat {
      host.sizeThatFits(in: CGSize(width: 390, height: 10000)).height
    }

    private static func root(_ content: some View, size: DynamicTypeSize) -> AnyView {
      AnyView(content.fixedSize(horizontal: false, vertical: true).environment(\.dynamicTypeSize, size))
    }

    private static func find(in view: UIView) -> [ReadOnlySelectableTextView] {
      if let match = view as? ReadOnlySelectableTextView {
        return [match]
      }
      return view.subviews.flatMap { find(in: $0) }
    }
  }
}
