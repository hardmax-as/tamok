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

  /// A cut moves forward to the next word when one starts within this many characters, so a line starts with a whole
  /// word; a longer word (a path, a URL) is cut inside instead.
  static let maxWordSnap = 24

  /// Where the shown part of `text` starts so that `ellipsis + text[start...] + suffix` fits in `lines` lines at
  /// `width`, as early as possible; `nil` when `prefix + text + suffix` fits as it is. `suffix` is the caret.
  static func start(
    of text: String, prefix: String = "", suffix: String = "", lines: Int, width: CGFloat, font: UIFont
  ) -> String.Index? {
    guard width > 0, lines > 0, !text.isEmpty else { return nil }
    func fits(_ string: String) -> Bool {
      lineCount(string, width: width, font: font) <= lines
    }
    let tail = text.suffix(maxTail)
    if tail.startIndex == text.startIndex, fits(prefix + text + suffix) {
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

  /// Up to `count` word starts before `index` (nearest last) and after it (nearest first), for SwiftUI to try.
  static func neighbours(of index: String.Index, in text: String, count: Int)
    -> (before: [String.Index], after: [String.Index])
  {
    var before: [String.Index] = []
    var current = index
    while before.count < count, current > text.startIndex {
      current = text.index(before: current)
      if isWordStart(current, in: text) {
        before.insert(current, at: 0)
      }
    }
    var after: [String.Index] = []
    current = index
    while after.count < count, current < text.endIndex {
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
      of: request.text, prefix: request.prefix, suffix: request.suffix, lines: request.lines, width: request.width,
      font: font
    ) {
      let around = NewestLines.neighbours(of: start, in: request.text, count: 2)
      starts = Array(around.before.suffix(1)) + [start] + around.after
    } else {
      starts = []
    }
    self.request = request
    return starts
  }
}

/// Lays out a text that shows its newest lines: as tall as the whole text (`subviews[1]`, hidden) up to the height of
/// a hidden reference text with the most lines shown (`subviews[0]`), and offers that size to the shown content
/// (`subviews[2]`).
struct NewestLinesLayout: Layout {
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
    guard subviews.count == 3 else { return .zero }
    let width = proposal.width.flatMap { $0.isFinite ? $0 : nil }
      ?? subviews[1].sizeThatFits(.unspecified).width
    let limit = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
    let whole = subviews[1].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
    return CGSize(width: width, height: min(limit, whole))
  }

  func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
    for subview in subviews {
      subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
  }
}
