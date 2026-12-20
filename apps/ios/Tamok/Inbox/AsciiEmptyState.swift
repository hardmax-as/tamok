import SwiftUI

/// Draws an `AsciiRange` in JetBrains Mono on a dark terminal panel. The panel is dark in both moods, like the
/// terminal view, so its colours are the reference's fixed Polarnatt values rather than palette tokens.
struct AsciiRangeView: View {
  var seed = AsciiRange.referenceSeed

  /// The cell height in points; a cell is 0.62 of that wide, as in the reference.
  static let cell: CGFloat = 11
  static let panel = Color(red: 0x0B / 255, green: 0x10 / 255, blue: 0x16 / 255)
  static let panelInk = Color(red: 0xEA / 255, green: 0xF2 / 255, blue: 0xF6 / 255)
  static let aurora = Color(red: 0x59 / 255, green: 0xE3 / 255, blue: 0xA7 / 255)

  var body: some View {
    Canvas { context, size in
      let columns = max(1, Int(size.width / (Self.cell * 0.62)))
      let rows = max(1, Int(size.height / Self.cell))
      let range = AsciiRange(columns: columns, rows: rows, seed: seed)
      let width = size.width / CGFloat(columns)
      let font = Font.custom(Typography.monoFamily, fixedSize: Self.cell)
      var resolved: [String: GraphicsContext.ResolvedText] = [:]
      for (row, line) in range.cells.enumerated() {
        for (column, cell) in line.enumerated() {
          guard let cell else {
            continue
          }
          let (color, tone) = Self.style(cell.kind)
          let key = "\(cell.character)\(tone)"
          let text = resolved[key] ?? context.resolve(
            Text(verbatim: String(cell.character)).font(font).foregroundStyle(color)
          )
          resolved[key] = text
          context.draw(text, at: CGPoint(x: CGFloat(column) * width, y: CGFloat(row) * Self.cell), anchor: .topLeading)
        }
      }
    }
    .accessibilityHidden(true)
  }

  /// The colour of a cell and a key for it (aurora alpha in tenths), after the reference.
  static func style(_ kind: AsciiRange.Kind) -> (Color, String) {
    switch kind {
    case let .aurora(band):
      let alpha = ((0.25 + band * 0.7) * 10).rounded() / 10
      return (aurora.opacity(alpha), "a\(alpha)")
    case .star:
      return (Color(red: 207 / 255, green: 227 / 255, blue: 238 / 255).opacity(0.6), "s")
    case let .ridge(snowy):
      return snowy
        ? (Color(red: 0xEA / 255, green: 0xF6 / 255, blue: 1), "r1")
        : (Color(red: 0x9F / 255, green: 0xB3 / 255, blue: 0xC2 / 255), "r0")
    case .flank:
      return (Color(red: 0x9F / 255, green: 0xB3 / 255, blue: 0xC2 / 255).opacity(0.85), "f")
    case .snow:
      return (Color(red: 0xDF / 255, green: 0xEA / 255, blue: 0xF0 / 255), "w")
    case let .rock(depth):
      let alpha = 0.5 - Double(min(depth, 12)) * 0.03
      return (Color(red: 120 / 255, green: 150 / 255, blue: 170 / 255).opacity(alpha), "k\(min(depth, 12))")
    }
  }
}

/// The empty inbox while the host is live but sees no agents: the mountain range in terminal
/// characters with "No agents running_" at its foot, the reason, and Retry.
struct AsciiEmptyState: View {
  let message: String
  let retry: () -> Void

  var body: some View {
    // The inbox's large title is the wordmark, so the panel does not repeat it.
    VStack(spacing: 18) {
      ZStack(alignment: .bottomLeading) {
        AsciiRangeView()
          .frame(height: 220)
          .padding(.horizontal, 10)
          .padding(.vertical, 8)
        HStack(alignment: .firstTextBaseline, spacing: 0) {
          Text("No agents running")
            .font(.mono(.subheadline, weight: .semibold))
            .foregroundStyle(AsciiRangeView.panelInk)
          BlinkingCursor(font: .mono(.subheadline, weight: .semibold), color: AsciiRangeView.aurora)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(AsciiRangeView.panel, in: .rect(cornerRadius: 6))
        .padding(.horizontal, 6)
        .padding(.bottom, 8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("ascii-empty-title")
      }
      .background(AsciiRangeView.panel)
      .clipShape(.rect(cornerRadius: 22, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
      Text(verbatim: message)
        .font(.hanken(.callout))
        .foregroundStyle(Palette.inkSecondary)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 8)
      Button("Retry", action: retry)
        .buttonStyle(.pill)
        .accessibilityIdentifier("retry-button")
    }
    .frame(maxWidth: .infinity)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("inbox-empty")
  }
}
