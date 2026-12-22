import CoreText
import SwiftUI
import UIKit

/// The newest lines of a long text, with "… " in front of the first one (TAM-282). SwiftUI's
/// `truncationMode(.head)` cuts only the start of the last line of a text that spans several lines, so a long
/// streaming reply showed its first lines, "…", and the end of the newest sentence, with the middle missing.
///
/// Core Text estimates where the shown part starts; the live card's `StreamingReplyText` lets SwiftUI pick the
/// longest of a few starts around that estimate that really fits, so a small difference in line breaking between the
/// two never shows a cut line.
enum NewestLines {
  static let ellipsis = "… "

  /// The longest tail looked at. Six lines of the widest card at the smallest text size hold far fewer characters.
  static let maxTail = 4000

  /// The newest characters whose six lines also set the card's height limit: about six lines at the default size.
  static let newestSample = 300

  /// A cut moves forward to the next word when one starts within this many characters, so a line starts with a whole
  /// word; a longer word (a path, a URL) is cut inside instead.
  static let maxWordSnap = 24

  /// Where the shown part of `text` starts so that `ellipsis + text[start...] + suffix` fits in `lines` lines at
  /// `width`, as early as possible; `nil` when `prefix + text + suffix` fits as it is. `suffix` is the caret.
  /// `wholeBelow`: the whole text counts as fitting only in fewer lines than that, so a text that fills every line,
  /// which SwiftUI may break into one line more, still gets a start.
  static func start(
    of text: String, prefix: String = "", suffix: String = "", lines: Int, wholeBelow: Int? = nil, width: CGFloat,
    font: UIFont
  ) -> String.Index? {
    guard width > 0, lines > 0, !text.isEmpty else { return nil }
    func fits(_ string: String) -> Bool {
      lineCount(string, width: width, font: font) <= lines
    }
    let tail = text.suffix(maxTail)
    if tail.startIndex == text.startIndex,
       lineCount(prefix + text + suffix, width: width, font: font) < (wholeBelow ?? lines + 1)
    {
      return nil
    }
    let starts = Array(tail.indices)
    func fits(from offset: Int) -> Bool {
      fits(ellipsis + tail[starts[offset]...] + suffix)
    }
    // The shortest tail that does not fit, by doubling from the end, then the first offset that fits between.
    var fitting = starts.count
    var length = 64
    var failing = -1
    while length < starts.count + 64 {
      let offset = max(0, starts.count - length)
      if fits(from: offset) {
        fitting = offset
        if offset == 0 {
          break
        }
        length *= 2
      } else {
        failing = offset
        break
      }
    }
    while fitting - failing > 1 {
      let middle = (failing + fitting) / 2
      if fits(from: middle) {
        fitting = middle
      } else {
        failing = middle
      }
    }
    guard fitting < starts.count else { return text.endIndex }
    return wordStart(atOrAfter: starts[fitting], in: text)
  }

  /// `index` when a word starts there, else the next word start within `maxWordSnap` characters, else `index`.
  static func wordStart(atOrAfter index: String.Index, in text: String) -> String.Index {
    var current = index
    for _ in 0 ... maxWordSnap {
      guard current < text.endIndex else { return index }
      if isWordStart(current, in: text) {
        return current
      }
      current = text.index(after: current)
    }
    return index
  }

  /// Up to `beforeCount` word starts before `index` and `afterCount` after it, in text order, for SwiftUI to try.
  static func neighbours(of index: String.Index, in text: String, before beforeCount: Int, after afterCount: Int)
    -> (before: [String.Index], after: [String.Index])
  {
    var before: [String.Index] = []
    var current = index
    while before.count < beforeCount, current > text.startIndex {
      current = text.index(before: current)
      if isWordStart(current, in: text) {
        before.insert(current, at: 0)
      }
    }
    var after: [String.Index] = []
    current = index
    while after.count < afterCount, current < text.endIndex {
      current = text.index(after: current)
      if current < text.endIndex, isWordStart(current, in: text) {
        after.append(current)
      }
    }
    return (before, after)
  }

  private static func isWordStart(_ index: String.Index, in text: String) -> Bool {
    guard !text[index].isWhitespace else { return false }
    return index == text.startIndex || text[text.index(before: index)].isWhitespace
  }

  /// The number of lines Core Text breaks `string` into at `width`.
  static func lineCount(_ string: String, width: CGFloat, font: UIFont) -> Int {
    let attributed = NSAttributedString(string: string, attributes: [.font: font])
    let framesetter = CTFramesetterCreateWithAttributedString(attributed)
    let path = CGPath(rect: CGRect(x: 0, y: 0, width: width, height: 1_000_000), transform: nil)
    let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
    return CFArrayGetCount(CTFrameGetLines(frame))
  }
}

/// What `NewestLinesCache` lays out: a text, what is drawn before it when it fits whole and after it (the caret), and
/// the room it has.
struct NewestLinesRequest: Equatable {
  var text: String
  var prefix = ""
  var suffix = ""
  var lines: Int
  var width: CGFloat
  var size: DynamicTypeSize

  /// Byte for byte: the cached starts are indices into `text`, and `String ==` also matches a canonically equivalent
  /// text (NFC and NFD) whose indices differ.
  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.text.utf8.elementsEqual(rhs.text.utf8) && lhs.prefix == rhs.prefix && lhs.suffix == rhs.suffix
      && lhs.lines == rhs.lines && lhs.width == rhs.width && lhs.size == rhs.size
  }
}

extension NewestLinesRequest {
  /// Word starts SwiftUI may try before Core Text's estimate, when it fits more on a line.
  static let startsBefore = 2
  /// Word starts after the estimate, about two lines' worth, when SwiftUI fits less on a line: Bold Text, a glyph
  /// from another font, or a different line-breaking rule. SwiftUI measures them only until one fits.
  static let startsAfter = 16
}

/// The starts SwiftUI tries, longest first, for a request; empty when the text fits whole. Remembers the last answer,
/// so the caret's blink and other redraws do not lay the text out again.
final class NewestLinesCache {
  private var request: NewestLinesRequest?
  private var starts: [String.Index] = []

  func starts(for request: NewestLinesRequest) -> [String.Index] {
    if request == self.request {
      return starts
    }
    let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(request.size))
    let font = Typography.uiFont(
      .callout,
      size: Typography.baseSize(.callout),
      weight: .regular,
      compatibleWith: traits
    )
    if let start = NewestLines.start(
      of: request.text, prefix: request.prefix, suffix: request.suffix, lines: request.lines,
      wholeBelow: request.lines, width: request.width, font: font
    ) {
      let around = NewestLines.neighbours(
        of: start, in: request.text, before: NewestLinesRequest.startsBefore, after: NewestLinesRequest.startsAfter
      )
      starts = around.before + [start] + around.after
    } else {
      starts = []
    }
    self.request = request
    return starts
  }
}

/// Lays out a text that shows its newest lines: as tall as the whole text (the second-to-last subview, hidden) up to
/// the tallest of the hidden references before it (parts of the text cut to the most lines shown, so the limit has the
/// text's own glyphs and line heights), and offers that size to the shown content (the last subview).
struct NewestLinesLayout: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
    guard subviews.count >= 3 else { return .zero }
    let whole = subviews[subviews.count - 2]
    let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? whole.sizeThatFits(.unspecified).width
    let fitting = ProposedViewSize(width: width, height: nil)
    let limit = subviews.dropLast(2).map { $0.sizeThatFits(fitting).height }.max() ?? 0
    return CGSize(width: width, height: min(limit, whole.sizeThatFits(fitting).height))
  }

  func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
    for subview in subviews {
      subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
  }
}
