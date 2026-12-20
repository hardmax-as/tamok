import SwiftUI
import TamokClient
import UIKit

/// Display values only: the header has no dependency on the app's host connections or session stores.
struct InboxHeaderStatus {
  let connections: [ConnectionPill]

  var title: String {
    if connections.count == 1, let connection = connections.first {
      return connection.title
    }
    return "\(connections.count) machines"
  }

  /// A dropped machine must remain visible even when another machine is live.
  var tone: ConnectionPill.Tone {
    if connections.isEmpty || connections.contains(where: { $0.tone == .dropped }) {
      return .dropped
    }
    return connections.contains(where: { $0.tone == .connecting }) ? .connecting : .live
  }

  var quality: HostLinkQuality {
    connections.first(where: { $0.tone == .live })?.quality ?? .unknown
  }

  var latency: String? {
    connections.count == 1 ? connections.first?.latency : nil
  }

  var accessibilityLabel: String {
    var parts = ["Tamok"]
    if connections.count != 1 {
      parts.append(title)
    }
    parts += connections.map { "\($0.title), \($0.status)" }
    if let label = quality.label {
      parts.append(label)
    }
    return parts.joined(separator: ", ")
  }
}

/// The native navigation bar owns layout and blur. Its glass capsule opens the same
/// machine details sheet as the expanded pills. Keeping the item mounted avoids toolbar relayout on scroll.
struct InboxHeaderBar: View {
  let status: InboxHeaderStatus
  let progress: CGFloat
  @Binding var mode: InboxMode
  let showsGroupMenu: Bool
  var showsHostsMode = true
  let scrollToTop: () -> Void
  let openConnections: () -> Void
  var revealSearch: (() -> Void)?
  var usageLevel: LimitsFormat.Level = .normal
  var openUsage: (() -> Void)?

  var body: some View {
    let crowded = showsGroupMenu && (openUsage != nil || revealSearch != nil)
    let spacing: CGFloat = crowded ? 4 : 6
    HStack(spacing: spacing) {
      Button(action: scrollToTop) {
        compactWordmark(size: 14, padding: 6)
          .frame(minWidth: 44, minHeight: 44)
          .contentShape(.rect)
      }
      .accessibilityLabel("Scroll to top")
      .accessibilityIdentifier("inbox-to-top")
      .layoutPriority(1)
      .controlGlass(interactive: true)
      if showsGroupMenu {
        InboxGroupMenu(mode: $mode, showsHostsMode: showsHostsMode)
          .frame(height: 44)
          .controlGlass(interactive: true)
      }
      Button(action: openConnections) {
        if crowded {
          Image(systemName: status.tone == .dropped ? "wifi.slash" : "network")
            .foregroundStyle(ConnectionBanner.color(status.tone))
            .frame(width: 44, height: 44)
            .contentShape(.rect)
        } else {
          ViewThatFits(in: .horizontal) {
            if !showsGroupMenu, revealSearch == nil, let latency = status.latency {
              HStack(spacing: 6) {
                host
                Text(verbatim: latency)
                  .font(.mono(.caption2))
                  .foregroundStyle(Palette.inkSecondary)
              }
              .fixedSize()
              .padding(.horizontal, 10)
            }
            host.fixedSize().padding(.horizontal, 10)
            Image(systemName: status.tone == .dropped ? "wifi.slash" : "network")
              .foregroundStyle(ConnectionBanner.color(status.tone))
          }
          .frame(minWidth: 44, minHeight: 44)
          .contentShape(.rect)
        }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(status.accessibilityLabel)
      .accessibilityValue(ConnectionBanner.toneName(status.tone))
      .accessibilityAction(named: "Scroll to top", scrollToTop)
      .accessibilityHint("Shows each machine's connection, latency and power.")
      .accessibilityIdentifier("inbox-header-compact")
      .controlGlass(interactive: true)
      if let openUsage {
        Button(action: openUsage) {
          Image(systemName: "gauge.with.dots.needle.67percent")
            .foregroundStyle(UsageStrip.color(for: usageLevel))
            .frame(width: 44, height: 44)
            .contentShape(.rect)
        }
        .accessibilityLabel("Usage limits")
        .accessibilityHint("Shows all usage windows and reset times.")
        .accessibilityIdentifier("inbox-usage-compact")
        .controlGlass(interactive: true)
      }
      if let revealSearch {
        Button(action: revealSearch) {
          Image(systemName: "magnifyingglass")
            .frame(width: 44, height: 44)
            .contentShape(.rect)
        }
        .accessibilityLabel("Search sessions")
        .accessibilityIdentifier("inbox-search-reveal")
        .controlGlass(interactive: true)
      }
    }
    .buttonStyle(.plain)
    .font(.hanken(.subheadline, weight: .semibold))
    .foregroundStyle(Palette.ink)
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    .opacity(progress)
    .allowsHitTesting(progress > 0.5)
    .accessibilityHidden(progress <= 0.5)
  }

  private func compactWordmark(size: CGFloat, padding: CGFloat) -> some View {
    Wordmark(size: size)
      .fixedSize()
      .padding(.horizontal, padding)
      .accessibilityIdentifier("inbox-wordmark-compact")
      .accessibilityHidden(true)
  }

  private var host: some View {
    HStack(spacing: 5) {
      Circle()
        .fill(ConnectionBanner.color(status.tone))
        .frame(width: 7, height: 7)
      LinkQualityMark(quality: status.quality)
      Text(verbatim: status.title)
        .font(.hanken(.caption, weight: .semibold))
        .foregroundStyle(Palette.ink)
        .lineLimit(1)
        .truncationMode(.tail)
    }
  }
}

/// The navigation bar otherwise sizes a SwiftUI Menu's native button to 36 points on iPhone.
private struct InboxGroupMenu: UIViewRepresentable {
  @Binding var mode: InboxMode
  var showsHostsMode = true

  func makeUIView(context _: Context) -> UIButton {
    let button = UIButton(type: .system)
    button.showsMenuAsPrimaryAction = true
    button.showsLargeContentViewer = true
    button.addInteraction(UILargeContentViewerInteraction())
    button.accessibilityLabel = "Group sessions"
    button.accessibilityIdentifier = "inbox-group-menu"
    return button
  }

  func updateUIView(_ button: UIButton, context _: Context) {
    var label = UIButton.Configuration.plain()
    label.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 6)
    label.image = UIImage(systemName: "chevron.down")
    label.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 11)
    label.imagePlacement = .trailing
    label.imagePadding = 4
    label.titleLineBreakMode = .byTruncatingTail
    label.baseForegroundColor = Palette.Token.ink.uiColor
    var title = AttributedString(mode.label)
    title.font = Typography.uiFont(.subheadline, size: 15, weight: .semibold)
    label.attributedTitle = title
    button.configuration = label
    button.accessibilityValue = mode.label
    button.largeContentTitle = mode.label
    let modes = showsHostsMode ? InboxMode.allCases : InboxMode.allCases.filter { $0 != .machine }
    button.menu = UIMenu(children: modes.map { group in
      UIAction(title: group.label, state: mode == group ? .on : .off) { _ in mode = group }
    })
  }

  func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context _: Context) -> CGSize? {
    let width = uiView.intrinsicContentSize.width
    return CGSize(width: max(44, min(width, proposal.width ?? width)), height: 44)
  }
}

/// The expanded header keeps its layout height while fading, so scroll geometry cannot feed back into itself.
struct InboxExpandedHeader<Connections: View>: View {
  let progress: CGFloat
  @ViewBuilder let connections: Connections
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Wordmark(size: 26)
        .padding(.horizontal, 4)
      connections
    }
    .padding(.bottom, 6)
    .opacity(1 - progress)
    .scaleEffect(reduceMotion ? 1 : 1 - 0.12 * progress, anchor: .topLeading)
    .allowsHitTesting(progress < 1)
    .accessibilityHidden(progress >= 1)
  }
}
