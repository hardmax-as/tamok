import SwiftUI
import UIKit

/// Read-only `UITextView` wrapper that gives chat messages true native iOS word-and-range text selection
/// (draggable blue handles, Copy, Select All, Look Up, Translate, Share) without letting a parent
/// `.contextMenu` swallow long-presses on the text itself.
///
/// The text is styled for the Dynamic Type size in SwiftUI's environment, not the text view's own traits, so it
/// scales exactly like the SwiftUI text around it, including under a `.dynamicTypeSize(...)` clamp, and is restyled
/// in the same update when that size changes (`SelectableTextDynamicTypeTests`).
struct SelectableTextView: UIViewRepresentable {
  /// Builds the styled text with fonts scaled for a trait collection that carries the content size category.
  private let styledText: (UITraitCollection) -> NSAttributedString
  var expandsWidth = true
  var isHeader = false
  var accessibilityIdentifierValue: String?
  var accessibilityValueText: String?

  init(
    plain text: String,
    style: UIFont.TextStyle = .body,
    size: CGFloat = 17,
    weight: UIFont.Weight = .regular,
    color: UIColor = Palette.Token.ink.uiColor,
    expandsWidth: Bool = true,
    accessibilityIdentifier: String? = nil,
    accessibilityValue: String? = nil
  ) {
    styledText = { traits in
      let font = Typography.uiFont(style, size: size, weight: weight, compatibleWith: traits)
      return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
    }
    self.expandsWidth = expandsWidth
    accessibilityIdentifierValue = accessibilityIdentifier
    accessibilityValueText = accessibilityValue
  }

  init(
    markdown text: AttributedString,
    style: UIFont.TextStyle = .body,
    size: CGFloat = 17,
    weight: UIFont.Weight = .regular,
    color: UIColor = Palette.Token.ink.uiColor,
    expandsWidth: Bool = true,
    isHeader: Bool = false
  ) {
    styledText = Self.markdown(text, style: style, size: size, weight: weight, color: color)
    self.expandsWidth = expandsWidth
    self.isHeader = isHeader
  }

  init(
    code text: AttributedString,
    style: UIFont.TextStyle = .footnote,
    size: CGFloat = 13,
    color: UIColor = Palette.Token.ink.uiColor
  ) {
    styledText = Self.code(text, style: style, size: size, color: color)
    expandsWidth = false
  }

  func makeCoordinator() -> Coordinator {
    Coordinator()
  }

  func makeUIView(context: Context) -> ReadOnlySelectableTextView {
    let view = ReadOnlySelectableTextView()
    view.delegate = context.coordinator
    view.isEditable = false
    view.isSelectable = true
    view.isScrollEnabled = false
    view.backgroundColor = .clear
    view.textContainerInset = .zero
    view.textContainer.lineFragmentPadding = 0
    view.textContainer.lineBreakMode = .byWordWrapping
    view.dataDetectorTypes = []
    // `updateContent` scales the fonts for SwiftUI's environment. UIKit's own rescaling only reacts when the view's
    // traits change, so a view that starts at another size than the app's (a snapshot) kept the app's size.
    view.adjustsFontForContentSizeCategory = false
    view.linkTextAttributes = [
      .foregroundColor: Palette.Token.ink.uiColor,
      .underlineStyle: NSUnderlineStyle.single.rawValue,
    ]
    view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    view.setContentHuggingPriority(.required, for: .vertical)
    updateContent(view, context: context)
    return view
  }

  func updateUIView(_ uiView: ReadOnlySelectableTextView, context: Context) {
    updateContent(uiView, context: context)
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize,
    uiView: ReadOnlySelectableTextView,
    context _: Context
  ) -> CGSize? {
    let proposedWidth = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
    let maxWidth = proposedWidth ?? CGFloat.greatestFiniteMagnitude
    let fitted = uiView.sizeThatFits(CGSize(width: maxWidth, height: .greatestFiniteMagnitude))
    let width: CGFloat = if expandsWidth, let proposedWidth {
      proposedWidth
    } else {
      ceil(min(fitted.width, maxWidth))
    }
    return CGSize(width: max(1, width), height: max(1, ceil(fitted.height)))
  }

  private func updateContent(_ view: ReadOnlySelectableTextView, context: Context) {
    let coordinator = context.coordinator
    let category = UIContentSizeCategory(context.environment.dynamicTypeSize)
    let attributedText = styledText(UITraitCollection(preferredContentSizeCategory: category))
    // Only replace attributedText when it changed so unrelated SwiftUI updates never clear an active selection.
    if coordinator.lastAttributedText != attributedText {
      view.attributedText = attributedText
      coordinator.lastAttributedText = attributedText
    }
    view.accessibilityTraits = isHeader ? [.staticText, .header] : [.staticText]
    // The label is what VoiceOver reads; the value adds the time (`SelectableTextAccessibilityTests`).
    view.accessibilityLabel = attributedText.string
    view.accessibilityIdentifier = accessibilityIdentifierValue
    // Only a change is written, so an update never clears a time that a row set with SwiftUI's `accessibilityValue`.
    if coordinator.lastAccessibilityValue != accessibilityValueText {
      view.accessibilityValue = accessibilityValueText
      coordinator.lastAccessibilityValue = accessibilityValueText
    }
  }

  /// Styles markdown runs (bold, italic, strikethrough, inline code and safe links) for a trait collection.
  private static func markdown(
    _ source: AttributedString,
    style: UIFont.TextStyle,
    size: CGFloat,
    weight: UIFont.Weight,
    color: UIColor
  ) -> (UITraitCollection) -> NSAttributedString {
    { traits in
      let result = NSMutableAttributedString()
      for run in source.runs {
        let piece = String(source[run.range].characters)
        let intent = run.inlinePresentationIntent ?? []
        let isCode = intent.contains(.code)
        let isBold = intent.contains(.stronglyEmphasized)
        let isItalic = intent.contains(.emphasized)
        let effectiveWeight: UIFont.Weight = isBold ? .bold : weight
        let font: UIFont = if isCode {
          Typography.monoUIFont(style, size: max(12, size - 1.5), weight: effectiveWeight, compatibleWith: traits)
        } else {
          Typography.uiFont(style, size: size, weight: effectiveWeight, italic: isItalic, compatibleWith: traits)
        }
        var attributes: [NSAttributedString.Key: Any] = [
          .font: font,
          .foregroundColor: color,
        ]
        if isCode {
          attributes[.backgroundColor] = Palette.Token.inkTertiary.uiColor.withAlphaComponent(0.16)
        }
        if intent.contains(.strikethrough) {
          attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
        if let link = run.link, AssistantMarkdown.isSafeLink(link) {
          attributes[.link] = link
        }
        result.append(NSAttributedString(string: piece, attributes: attributes))
      }
      return result
    }
  }

  /// Styles a code block, keeping each run's syntax highlight colour, for a trait collection.
  private static func code(
    _ source: AttributedString,
    style: UIFont.TextStyle,
    size: CGFloat,
    color: UIColor
  ) -> (UITraitCollection) -> NSAttributedString {
    { traits in
      let font = Typography.monoUIFont(style, size: size, compatibleWith: traits)
      let result = NSMutableAttributedString()
      for run in source.runs {
        let piece = String(source[run.range].characters)
        let foreground: UIColor = if let swiftColor = run.foregroundColor {
          UIColor(swiftColor)
        } else {
          color
        }
        result.append(NSAttributedString(
          string: piece,
          attributes: [.font: font, .foregroundColor: foreground]
        ))
      }
      return result
    }
  }

  final class Coordinator: NSObject, UITextViewDelegate {
    var lastAttributedText: NSAttributedString?
    var lastAccessibilityValue: String?

    func textView(
      _: UITextView,
      primaryActionFor textItem: UITextItem,
      defaultAction: UIAction
    ) -> UIAction? {
      if case let .link(url) = textItem.content, AssistantMarkdown.isSafeLink(url) {
        return defaultAction
      }
      return nil
    }
  }
}

final class ReadOnlySelectableTextView: UITextView {
  private var spokenValue: String?

  /// `UITextView` can speak its text as its value. The text is already the label, so a view without a time answers
  /// with an empty value and never asks `super`: VoiceOver would read the text twice.
  override var accessibilityValue: String? {
    get { spokenValue ?? "" }
    set { spokenValue = newValue }
  }

  override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
    if action == #selector(UIResponderStandardEditActions.paste(_:))
      || action == #selector(UIResponderStandardEditActions.cut(_:))
      || action == #selector(UIResponderStandardEditActions.delete(_:))
    {
      return false
    }
    return super.canPerformAction(action, withSender: sender)
  }
}
