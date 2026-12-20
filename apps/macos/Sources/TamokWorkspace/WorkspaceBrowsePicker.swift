import AppKit
import SwiftUI
import TamokClient

struct WorkspaceBrowsePicker: View {
  @Binding var selection: InboxMode
  @Environment(\.colorScheme) private var colorScheme

  /// The header stays one control high. Each segment's tooltip and the control's VoiceOver help explain it.
  var body: some View {
    BrowseSegments(selection: $selection, colorScheme: colorScheme)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
  }
}

private struct BrowseSegments: NSViewRepresentable {
  @Binding var selection: InboxMode
  let colorScheme: ColorScheme

  private static let segments: [(label: String, mode: InboxMode)] = [
    ("Repositories", .folder), ("Inbox", .status),
  ]

  /// What the selected view lists, for a first-time user: the segment tooltip and VoiceOver help.
  static func summary(for mode: InboxMode) -> String {
    switch mode {
    case .folder: "Repositories, worktrees and terminals on this Mac and paired Macs."
    case .status: "Sessions on paired Macs, sorted by who needs you."
    case .recent, .machine, .agent: "Sessions on paired Macs."
    }
  }

  func makeCoordinator() -> Coordinator {
    Coordinator(selection: $selection)
  }

  func makeNSView(context: Context) -> NSSegmentedControl {
    let control = NSSegmentedControl()
    control.trackingMode = .selectOne
    control.segmentDistribution = .fillProportionally
    control.target = context.coordinator
    control.action = #selector(Coordinator.selectSegment(_:))
    control.setAccessibilityLabel("Browse sessions")
    control.segmentCount = Self.segments.count
    for (index, segment) in Self.segments.enumerated() {
      control.setLabel(segment.label, forSegment: index)
      control.setToolTip(Self.summary(for: segment.mode), forSegment: index)
    }
    // A neutral selected segment, never the system accent (TAM-175).
    control.selectedSegmentBezelColor = Self.bezelColor(for: colorScheme)
    return control
  }

  func updateNSView(_ control: NSSegmentedControl, context: Context) {
    context.coordinator.selection = $selection
    control.selectedSegmentBezelColor = Self.bezelColor(for: colorScheme)
    control.selectedSegment = Self.segments.firstIndex { $0.mode == selection } ?? -1
    control.setAccessibilityHelp(Self.summary(for: selection))
  }

  private static func bezelColor(for colorScheme: ColorScheme) -> NSColor {
    colorScheme == .light ? NSColor(white: 0, alpha: 0.12) : NSColor(white: 1, alpha: 0.24)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSegmentedControl, context _: Context) -> CGSize? {
    let natural = nsView.intrinsicContentSize
    return CGSize(width: proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? natural.width, height: natural.height)
  }

  final class Coordinator {
    var selection: Binding<InboxMode>
    init(selection: Binding<InboxMode>) {
      self.selection = selection
    }

    @objc func selectSegment(_ sender: NSSegmentedControl) {
      let index = sender.selectedSegment
      guard BrowseSegments.segments.indices.contains(index) else { return }
      selection.wrappedValue = BrowseSegments.segments[index].mode
    }
  }
}
