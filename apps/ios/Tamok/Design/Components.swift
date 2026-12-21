import SwiftUI

/// A full-width capsule button. `.primary` is ink with an on-ink label (granite on snow, snow at night);
/// `.secondary` is the card colour with a control border; `.destructive` is the secondary pill in the failed
/// accent.
struct PillButtonStyle: ButtonStyle {
  enum Kind {
    case primary
    case secondary
    case destructive
  }

  var kind: Kind = .primary
  /// `false` keeps the pill as wide as its label, for pills that sit side by side with fixed widths.
  var fullWidth = true
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.hanken(.body, weight: .semibold))
      .lineLimit(2)
      .multilineTextAlignment(.center)
      .foregroundStyle(foreground)
      .padding(.horizontal, 20)
      .padding(.vertical, 14)
      .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: 50)
      .background(background, in: .capsule)
      .overlay {
        if kind != .primary {
          Capsule().strokeBorder(Palette.controlBorder, lineWidth: 1)
        }
      }
      .opacity(isEnabled ? 1 : 0.4)
      .scaleEffect(configuration.isPressed ? 0.98 : 1)
      .animation(.snappy(duration: 0.15), value: configuration.isPressed)
      .contentShape(.capsule)
  }

  private var foreground: Color {
    switch kind {
    case .primary: Palette.onInk
    case .secondary: Palette.ink
    case .destructive: Palette.failed
    }
  }

  private var background: Color {
    kind == .primary ? Palette.ink : Palette.card
  }
}

extension ButtonStyle where Self == PillButtonStyle {
  static var pill: PillButtonStyle {
    PillButtonStyle()
  }

  static func pill(_ kind: PillButtonStyle.Kind, fullWidth: Bool = true) -> PillButtonStyle {
    PillButtonStyle(kind: kind, fullWidth: fullWidth)
  }
}

/// A small capsule for secondary controls (Retry, quick keys): card colour, control border, ink label.
struct ChipButtonStyle: ButtonStyle {
  var monospaced = false
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(font)
      .foregroundStyle(Palette.ink)
      .padding(.horizontal, 12)
      .padding(.vertical, 7)
      .frame(minWidth: 40, minHeight: 32)
      .background(configuration.isPressed ? Palette.bubble : Palette.card, in: .capsule)
      .overlay(Capsule().strokeBorder(Palette.controlBorder, lineWidth: 1))
      .opacity(isEnabled ? 1 : 0.4)
      .contentShape(.capsule)
  }

  private var font: Font {
    monospaced ? .mono(.footnote, weight: .semibold) : .hanken(.footnote, weight: .semibold)
  }
}

extension ButtonStyle where Self == ChipButtonStyle {
  static var chip: ChipButtonStyle {
    ChipButtonStyle()
  }

  static var monospacedChip: ChipButtonStyle {
    ChipButtonStyle(monospaced: true)
  }
}

/// The card surface: the card colour on the page, rounded, no shadow. A hairline rim only where a card
/// needs separating from a surface of nearly the same colour.
struct CardBackground: ViewModifier {
  var radius: CGFloat = Palette.cardRadius
  var border: Color?

  func body(content: Content) -> some View {
    content
      .background(Palette.card, in: .rect(cornerRadius: radius))
      .overlay {
        if let border {
          RoundedRectangle(cornerRadius: radius).strokeBorder(border, lineWidth: 1)
        }
      }
  }
}

extension View {
  /// Puts the view on a rounded card (`CardBackground`).
  func cardBackground(radius: CGFloat = Palette.cardRadius, border: Color? = nil) -> some View {
    modifier(CardBackground(radius: radius, border: border))
  }
}

/// A tappable card with a selection mark: an outlined circle when unselected; a 1.5 pt ink border and a
/// filled ink check circle when selected; or a subtle lock glyph when locked to live-terminal inspection.
struct SelectableCard<Label: View>: View {
  let isSelected: Bool
  var isLocked = false
  let action: () -> Void
  @ViewBuilder let label: Label

  var body: some View {
    Button(action: action) {
      HStack(alignment: .center, spacing: 12) {
        label
          .frame(maxWidth: .infinity, alignment: .leading)
        SelectionMark(isSelected: isSelected, isLocked: isLocked)
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 14)
      .frame(minHeight: 52)
      .background(Palette.card, in: .rect(cornerRadius: 14))
      .overlay {
        RoundedRectangle(cornerRadius: 14)
          .strokeBorder(
            isSelected ? Palette.cardSelectedBorder : Palette.controlBorder,
            lineWidth: isSelected ? Palette.selectedBorderWidth : 1
          )
      }
      .contentShape(.rect(cornerRadius: 14))
    }
    .buttonStyle(SelectableCardPressStyle(isSelected: isSelected))
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }
}

/// The outlined circle / filled ink check / lock mark at the trailing edge of a `SelectableCard`.
struct SelectionMark: View {
  let isSelected: Bool
  var isLocked = false
  @ScaledMetric(relativeTo: .body) private var size: CGFloat = 22

  var body: some View {
    ZStack {
      if isSelected {
        Circle().fill(Palette.ink)
        Image(systemName: "checkmark")
          .font(.system(size: size * 0.5, weight: .bold))
          .foregroundStyle(Palette.onInk)
      } else if isLocked {
        Circle().fill(Palette.ink.opacity(0.06))
        Image(systemName: "lock.fill")
          .font(.system(size: size * 0.45, weight: .semibold))
          .foregroundStyle(Palette.inkTertiary)
      } else {
        Circle().strokeBorder(Palette.inkTertiary, lineWidth: 1.5)
      }
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }
}

private struct SelectableCardPressStyle: ButtonStyle {
  let isSelected: Bool
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .foregroundStyle(Palette.ink)
      .opacity(opacity(pressed: configuration.isPressed))
  }

  /// A selected card stays at full strength while its answer is on the way and the others are disabled.
  private func opacity(pressed: Bool) -> Double {
    if !isEnabled {
      return isSelected ? 1 : 0.5
    }
    return pressed ? 0.7 : 1
  }
}

/// A section title on the page: semibold ink, sentence case.
struct SectionTitle: View {
  let title: String

  var body: some View {
    Text(verbatim: title)
      .font(.hanken(.title3, weight: .bold))
      .foregroundStyle(Palette.ink)
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityAddTraits(.isHeader)
  }
}

/// An empty or error state in Tamok's type: a symbol in a soft circle, a bold title, the reason in warm grey
/// and optional actions. Replaces `ContentUnavailableView`, whose fonts can't be changed.
struct EmptyStateView<Actions: View>: View {
  let title: String
  /// Nil shows a spinner: something is on its way.
  let symbol: String?
  /// Empty leaves the line out.
  let message: String
  @ViewBuilder let actions: Actions
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    VStack(spacing: 14) {
      mark
        .font(.system(size: 26, weight: .semibold))
        .foregroundStyle(Palette.ink)
        .frame(width: 64, height: 64)
        .background(Palette.card, in: .circle)
        .overlay(Circle().strokeBorder(Palette.hairline, lineWidth: 1))
        .accessibilityHidden(true)
      Text(verbatim: title)
        .font(.hanken(.title2, weight: .bold))
        .foregroundStyle(Palette.ink)
        .multilineTextAlignment(.center)
      if !message.isEmpty {
        Text(verbatim: message)
          .font(.hanken(.callout))
          .foregroundStyle(Palette.inkSecondary)
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
      }
      actions
        .padding(.top, 8)
    }
    .padding(.horizontal, 24)
    .frame(maxWidth: .infinity)
    .accessibilityElement(children: .contain)
  }

  @ViewBuilder private var mark: some View {
    if let symbol {
      Image(systemName: symbol)
    } else if reduceMotion {
      Image(systemName: "arrow.triangle.2.circlepath")
    } else {
      ProgressView().tint(Palette.ink)
    }
  }
}

extension EmptyStateView where Actions == EmptyView {
  init(title: String, symbol: String, message: String) {
    self.init(title: title, symbol: symbol, message: message) { EmptyView() }
  }
}
