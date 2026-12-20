import SwiftUI

/// The composer's outline (TAM-161): a capsule while the text fits on one line, at any text size, and a rounded
/// rectangle with the same corners once it wraps or holds attachments.
nonisolated struct ComposerShape: InsettableShape {
  /// Half the height of one line of the composer at the current text size.
  var maxRadius: CGFloat
  var inset: CGFloat = 0

  func path(in rect: CGRect) -> Path {
    let frame = rect.insetBy(dx: inset, dy: inset)
    let radius = max(0, min(frame.height / 2, maxRadius - inset))
    return RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: frame)
  }

  func inset(by amount: CGFloat) -> ComposerShape {
    var shape = self
    shape.inset += amount
    return shape
  }
}

/// A small filled circle with a glyph, centred in a 44 pt hit target: Send and Stop.
struct ComposerRoundGlyph: View {
  let symbol: String
  let fill: Color
  var dimmed = false

  var body: some View {
    Image(systemName: symbol)
      .font(.system(size: 13, weight: .bold))
      .foregroundStyle(Palette.onInk)
      .frame(width: 30, height: 30)
      .background(fill, in: .circle)
      .opacity(dimmed ? 0.35 : 1)
      .frame(width: 44, height: 44)
      .contentShape(.rect)
  }
}

/// A plain glyph in a 44 pt hit target: the attachment `+`.
struct ComposerPlainGlyph: View {
  let symbol: String

  var body: some View {
    Image(systemName: symbol)
      .font(.system(size: 19, weight: .regular))
      .foregroundStyle(Palette.ink)
      .frame(width: 44, height: 44)
      .contentShape(.rect)
  }
}
