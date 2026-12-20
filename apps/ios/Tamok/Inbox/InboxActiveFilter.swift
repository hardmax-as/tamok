import SwiftUI
import TamokClient

/// The inbox's "Active" filter, the iPhone counterpart of Tamok Workspace's sidebar filter: a green dot, "Active" and
/// the live count. One tap shows only the sessions that are working or waiting for the user (`InboxActivity`);
/// Clear, or a second tap, shows every session again. Remembered per device (`InboxStorageKey.activeOnly`).
struct InboxActiveFilterBar: View {
  @Binding var isOn: Bool
  let activeCount: Int
  @Environment(\.colorScheme) private var colorScheme
  @ScaledMetric(relativeTo: .footnote) private var dotSize: CGFloat = 7

  var body: some View {
    HStack(spacing: 6) {
      Button { isOn.toggle() } label: { chip }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.accessibilityLabel(count: activeCount))
        .accessibilityValue(Self.accessibilityValue(isOn: isOn))
        .accessibilityHint(isOn ? "Shows every session again." : "Shows only sessions that are working or need you.")
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityIdentifier("inbox-active-filter")
      if isOn {
        Button { isOn = false } label: { clear }
          .accessibilityLabel("Clear filter")
          .accessibilityHint("Shows every session again.")
          .accessibilityIdentifier("inbox-active-filter-clear")
      }
      Spacer(minLength: 0)
    }
    .buttonStyle(.plain)
  }

  private var chip: some View {
    HStack(spacing: 6) {
      Circle()
        .fill(activeCount > 0 ? Palette.edgeWorking : Palette.idle)
        .frame(width: dotSize, height: dotSize)
        // On the white selected capsule the dot takes the Daggry green, which keeps its contrast.
        .environment(\.colorScheme, isOn ? .light : colorScheme)
      Text("Active")
        .font(.hanken(.footnote, weight: .semibold))
      Text(verbatim: "\(activeCount)")
        .font(.mono(.footnote, weight: .medium))
        .foregroundStyle(isOn ? Color.black.opacity(0.64) : Palette.inkSecondary)
    }
    .foregroundStyle(isOn ? Color.black : Palette.ink)
    .lineLimit(1)
    .padding(.horizontal, 12)
    .frame(minHeight: 32)
    .background {
      if isOn {
        SelectedCapsule()
      }
    }
    .controlGlass(interactive: true)
    .overlay {
      if !isOn {
        Capsule().strokeBorder(Palette.controlBorder).allowsHitTesting(false)
      }
    }
    .frame(minHeight: 44)
    .contentShape(.rect)
  }

  private var clear: some View {
    HStack(spacing: 4) {
      Image(systemName: "xmark.circle.fill")
        .imageScale(.small)
      Text("Clear")
        .font(.hanken(.footnote, weight: .medium))
    }
    .foregroundStyle(Palette.inkSecondary)
    .lineLimit(1)
    .padding(.horizontal, 10)
    .frame(minHeight: 32)
    .controlGlass(interactive: true)
    .frame(minHeight: 44)
    .contentShape(.rect)
  }

  static func accessibilityLabel(count: Int) -> String {
    switch count {
    case 0: "Active, no sessions"
    case 1: "Active, 1 session"
    default: "Active, \(count) sessions"
    }
  }

  static func accessibilityValue(isOn: Bool) -> String {
    isOn ? "Filter on" : "Filter off"
  }
}

/// What the inbox shows when the Active filter leaves nothing, with a way back to every session.
struct InboxActiveEmptyState: View {
  let searching: Bool
  let clear: () -> Void

  var body: some View {
    ContentUnavailableView {
      Label(searching ? "No matching active sessions" : "No active sessions", systemImage: "moon.zzz")
    } description: {
      Text("No session is working or waiting for you right now.")
    } actions: {
      Button("Show all sessions", action: clear)
        .buttonStyle(.chip)
        .accessibilityIdentifier("inbox-active-empty-clear")
    }
    .accessibilityIdentifier("inbox-active-empty")
  }
}
