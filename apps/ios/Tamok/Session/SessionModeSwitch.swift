import SwiftUI

/// The pane buttons share the floating title’s glass and keep at least a 44-point tap target.
struct SessionModeSwitch: View {
  @Binding var mode: SessionDetailModel.Mode

  var compact = false
  var expand: () -> Void = {}
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  static func symbol(for mode: SessionDetailModel.Mode) -> String {
    switch mode {
    case .chat: "bubble.left"
    case .terminal: "apple.terminal"
    case .changes: "plusminus"
    }
  }

  var body: some View {
    let minimized = compact && !voiceOver
    Group {
      if minimized {
        Button(action: expand) {
          Label(mode.rawValue, systemImage: Self.symbol(for: mode))
            .labelStyle(.titleAndIcon)
            .font(.hanken(.caption, weight: .semibold))
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .controlGlass(interactive: true)
            .frame(minHeight: 44)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Show all panes")
        .accessibilityIdentifier("detail-mode-compact")
      } else {
        segments
      }
    }
    .animation(reduceMotion || voiceOver ? nil : .snappy(duration: 0.22), value: minimized)
  }

  private var segments: some View {
    HStack(spacing: 0) {
      ForEach(SessionDetailModel.Mode.allCases) { tab in
        Button {
          mode = tab
        } label: {
          Segment(symbol: Self.symbol(for: tab), selected: mode == tab)
        }
        .accessibilityLabel(tab.rawValue)
        .accessibilityAddTraits(mode == tab ? .isSelected : [])
        .accessibilityShowsLargeContentViewer {
          Label(tab.rawValue, systemImage: Self.symbol(for: tab))
        }
      }
    }
    .buttonStyle(.plain)
    .padding(.horizontal, 2)
    .controlGlass()
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("detail-mode-picker")
  }
}

/// The neutral selection remains visible in both appearances.
private struct Segment: View {
  let symbol: String
  let selected: Bool
  @ScaledMetric(relativeTo: .caption) private var symbolSize: CGFloat = 14

  var body: some View {
    Image(systemName: symbol)
      .font(.system(size: symbolSize, weight: .semibold))
      .foregroundStyle(selected ? Color.black : Palette.ink)
      // Three 100-point segments plus their padding fit the 320-point layout at the largest text size.
      .frame(width: min(100, max(40, 2 * symbolSize + 12)), height: max(32, symbolSize + 12))
      .background {
        if selected {
          SelectedCapsule()
        }
      }
      .padding(.horizontal, 2)
      .padding(.vertical, 6)
      .contentShape(.rect)
  }
}

/// Accumulate travel away from the last turning point. A few points of jitter leave the control alone.
@Observable
final class SessionSwitcherScroll {
  private(set) var compact = false
  @ObservationIgnored private var travel: CGFloat = 0

  func scrolled(from previous: CGFloat, to offset: CGFloat) {
    guard offset > 1 else {
      expand()
      return
    }
    let delta = offset - previous
    travel = compact ? min(0, travel + delta) : max(0, travel + delta)
    if abs(travel) >= 24 {
      compact.toggle()
      travel = 0
    }
  }

  func expand() {
    compact = false
    travel = 0
  }
}
