import SwiftUI
import TamokClient
import TamokProtocol

struct ConversationRow: Identifiable {
  let id: String
  var entries: [TranscriptEntry]

  var dayHeader: Date?

  static func group(_ entries: [TranscriptEntry], calendar: Calendar = .autoupdatingCurrent) -> [Self] {
    var rows: [Self] = []
    var previousDay: Date?
    for entry in entries {
      let day = entry.timestamp.map { calendar.startOfDay(for: $0) }
      let header = day != previousDay ? day : nil
      previousDay = day ?? previousDay
      if header == nil, entry.role == .tool, rows.last?.entries.first?.role == .tool {
        rows[rows.count - 1].entries.append(entry)
      } else {
        rows.append(Self(id: entry.id, entries: [entry], dayHeader: header))
      }
    }
    return rows
  }

  var images: [FileReference] {
    var seen = Set<String>()
    return entries.flatMap { $0.toolResult?.imageIDs ?? [] }
      .filter { seen.insert($0).inserted }
      .map { .init(path: $0, kind: .image) }
  }

  var failures: Int {
    entries.count { $0.toolResult?.failed == true }
  }

  var summary: String {
    var order: [String] = []
    var counts: [String: Int] = [:]
    for entry in entries {
      let name = entry.toolName ?? "Tool"
      if counts[name] == nil {
        order.append(name)
      }
      counts[name, default: 0] += 1
    }
    let names = order.map { name in
      let count = counts[name] ?? 1
      return count > 1 ? "\(name) ×\(count)" : name
    }
    var parts = ["\(entries.count) tool call" + (entries.count == 1 ? "" : "s"), names.joined(separator: ", ")]
    if let start = entries.compactMap(\.timestamp).min(),
       let end = entries.compactMap({ $0.toolResult?.endedAt ?? $0.timestamp }).max()
    {
      let seconds = end.timeIntervalSince(start).rounded()
      if seconds >= 1 {
        parts.append("\(seconds.formatted(.number.precision(.fractionLength(0)))) s")
      }
    }
    return parts.joined(separator: " · ")
  }
}

/// A run of tool calls as one collapsible group (TAM-155). The header is a pinned section header: while the
/// expanded group is on screen it stays at the top of the transcript. A tap anywhere on the expanded content
/// collapses the group, except on its buttons (file chips, images, links) and its selectable code, which keep their
/// own taps. Collapsing while the header is pinned scrolls back to the header, so the reader lands at the group
/// instead of further down. The card is drawn as a header part and a content part, so the pinned header covers what
/// scrolls under it. VoiceOver gets a Collapse action on the expanded content.
struct ToolGroupView: View {
  let row: ConversationRow
  let previews: FilePreviewCache?
  let open: (FileReference) -> Void
  /// Scrolls the transcript so the view with this id sits at the top (`ChatView`).
  let reveal: (String) -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var expanded: Bool
  @State private var visibleLimit = Self.initialVisibleLimit
  @State private var headerBottom: CGFloat = 0
  @State private var contentTop: CGFloat = 0

  /// The transcript's row spacing (`ChatView`), which the content closes so that header and content form one card.
  static let rowSpacing: CGFloat = 16
  /// Initial number of tool calls rendered when expanding a large group to avoid synchronous main-thread layout spikes.
  static let initialVisibleLimit = 20
  static let pageIncrement = 30
  /// Cap per-entry inline text/output length before offering a per-entry "Show full output" toggle.
  static let maxInlineCharacters = 800
  /// Disable spring height animation above this entry count so large expansions never stall `LazyVStack`.
  static let animationEntryThreshold = 12
  private static let radius: CGFloat = 12

  static func inlinePreview(_ text: String, limit: Int = maxInlineCharacters) -> (text: String, truncated: Bool) {
    guard text.count > limit else { return (text, false) }
    return (String(text.prefix(limit)) + "…", true)
  }

  static func nextVisibleLimit(current: Int, total: Int, increment: Int = pageIncrement) -> Int {
    min(total, current + increment)
  }

  init(
    row: ConversationRow,
    previews: FilePreviewCache?,
    open: @escaping (FileReference) -> Void,
    expanded: Bool = false,
    reveal: @escaping (String) -> Void = { _ in }
  ) {
    self.row = row
    self.previews = previews
    self.open = open
    self.reveal = reveal
    _expanded = State(initialValue: expanded)
  }

  private var hasContent: Bool {
    expanded || (previews != nil && !row.images.isEmpty)
  }

  /// The expanded content's top has scrolled under the pinned header.
  private var headerPinned: Bool {
    expanded && contentTop < headerBottom - 1
  }

  var body: some View {
    Section {
      if hasContent {
        content
          .padding(.top, -Self.rowSpacing)
      }
    } header: {
      header
    }
  }

  private var header: some View {
    Button {
      if expanded {
        collapse()
      } else if row.entries.count > Self.animationEntryThreshold || reduceMotion {
        expanded = true
      } else {
        withAnimation(.snappy) { expanded = true }
      }
    } label: {
      HStack(alignment: .firstTextBaseline, spacing: 7) {
        Image(systemName: expanded ? "chevron.down" : "chevron.right")
        Text(verbatim: row.summary).lineLimit(1)
        if row.failures > 0 {
          Text("✕ \(row.failures)")
            .foregroundStyle(.red)
            .accessibilityLabel("\(row.failures) failed")
        }
        Spacer(minLength: 0)
      }
      .font(.hanken(.footnote, weight: .semibold))
      .foregroundStyle(Palette.inkSecondary)
      .padding(.horizontal, 12)
      .padding(.top, 12)
      .padding(.bottom, hasContent ? 8 : 12)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityValue(expanded ? "Expanded" : "Collapsed")
    .accessibilityIdentifier("transcript-tool-\(row.id)")
    .background(Palette.card, in: CardPart(part: hasContent ? .top : .whole, radius: Self.radius))
    .overlay {
      CardPart(part: hasContent ? .top : .whole, radius: Self.radius, outline: true)
        .stroke(Palette.hairline, lineWidth: 1)
    }
    .id(row.id)
    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .scrollView).maxY } action: { headerBottom = $0 }
  }

  private var content: some View {
    VStack(alignment: .leading, spacing: 8) {
      if expanded {
        let limit = min(visibleLimit, row.entries.count)
        let remaining = row.entries.count - limit
        ForEach(row.entries.prefix(limit)) { entry in
          ToolGroupEntryRow(entry: entry, previews: previews, open: open)
        }
        .font(.mono(.caption))
        if remaining > 0 {
          Divider()
          HStack(spacing: 12) {
            let step = min(Self.pageIncrement, remaining)
            Button("Show \(step) more (\(remaining) left)") {
              visibleLimit = Self.nextVisibleLimit(current: visibleLimit, total: row.entries.count)
            }
            .font(.hanken(.footnote, weight: .semibold))
            .foregroundStyle(Palette.ink)
            .accessibilityIdentifier("transcript-tool-show-more-\(row.id)")
            if remaining > Self.pageIncrement {
              Button("Show all \(row.entries.count)") {
                visibleLimit = row.entries.count
              }
              .font(.hanken(.footnote, weight: .medium))
              .foregroundStyle(Palette.inkSecondary)
              .accessibilityIdentifier("transcript-tool-show-all-\(row.id)")
            }
            Spacer(minLength: 0)
          }
          .buttonStyle(.plain)
          .padding(.top, 2)
        }
      }
      if let previews {
        let references = row.images
        if !references.isEmpty {
          FileReferenceStrip(
            references: references,
            previews: previews,
            open: open,
            sizes: row.entries
              .reduce(into: [:]) { $0.merge($1.fileSizes ?? [:]) { first, _ in first } }
          )
        }
      }
    }
    .padding(.horizontal, 12)
    .padding(.bottom, 12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Palette.card, in: CardPart(part: .bottom, radius: Self.radius))
    .overlay { CardPart(part: .bottom, radius: Self.radius, outline: true).stroke(Palette.hairline, lineWidth: 1) }
    .contentShape(.rect)
    .onTapGesture {
      if expanded {
        collapse()
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityActions {
      if expanded {
        Button("Collapse", action: collapse)
      }
    }
    .accessibilityIdentifier("transcript-tool-content-\(row.id)")
    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .scrollView).minY } action: { contentTop = $0 }
  }

  private func collapse() {
    visibleLimit = Self.initialVisibleLimit
    // Read before collapsing: a collapsed group is never pinned.
    let wasPinned = headerPinned
    if wasPinned || row.entries.count > Self.animationEntryThreshold || reduceMotion {
      // At once: large groups or a pinned header would animate against the scroll-back or stall main thread.
      expanded = false
      if wasPinned {
        reveal(row.id)
      }
    } else {
      withAnimation(.snappy) { expanded = false }
    }
  }
}

/// Renders one expanded tool call with bounded inline previews so large tool outputs never stall CoreText layout.
private struct ToolGroupEntryRow: View {
  let entry: TranscriptEntry
  let previews: FilePreviewCache?
  let open: (FileReference) -> Void
  @State private var showFullText = false
  @State private var showFullOutput = false

  var body: some View {
    let textPreview = showFullText ? (entry.text, false) : ToolGroupView.inlinePreview(entry.text)
    Divider()
    HStack {
      Text(verbatim: entry.toolName ?? "Tool").bold()
      if entry.toolResult?.failed == true {
        Text("Failed").foregroundStyle(.red)
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("transcript-tool-name-\(entry.id)")
    Text(verbatim: textPreview.0)
      .modifier(SelectableCode())
      .accessibilityIdentifier("transcript-tool-output-\(entry.id)")
    if textPreview.1 {
      Button("Show full command (\(entry.text.count) chars)") { showFullText = true }
        .buttonStyle(.plain)
        .font(.hanken(.caption, weight: .semibold))
        .foregroundStyle(Palette.inkSecondary)
    }
    if let output = entry.toolResult?.output, !output.isEmpty {
      let outputPreview = showFullOutput ? (output, false) : ToolGroupView.inlinePreview(output)
      Text(verbatim: outputPreview.0)
        .foregroundStyle(Palette.inkSecondary)
        .modifier(SelectableCode())
        .accessibilityIdentifier("transcript-tool-result-\(entry.id)")
      if outputPreview.1 {
        Button("Show full output (\(output.count) chars)") { showFullOutput = true }
          .buttonStyle(.plain)
          .font(.hanken(.caption, weight: .semibold))
          .foregroundStyle(Palette.inkSecondary)
      }
    }
    if let previews {
      let refs = FileReferences.references(in: entry)
      if !refs.isEmpty {
        FileReferenceStrip(
          references: refs,
          previews: previews,
          open: open,
          sizes: entry.fileSizes ?? [:],
          refusals: entry.fileRefusals ?? [:]
        )
      }
    }
  }
}

/// A tool call's command or output: selectable, and a tap on it stays with it, so that selecting never collapses
/// the group (TAM-155). A single tap on selectable text would otherwise reach the group's collapse gesture.
private struct SelectableCode: ViewModifier {
  func body(content: Content) -> some View {
    content
      .textSelection(.enabled)
      .onTapGesture {}
  }
}

/// The tool group card, whole or as its header (top) or content (bottom) part. As an outline it leaves the joining
/// edge open, so the two parts draw one card with a single hairline around it.
private nonisolated struct CardPart: Shape {
  enum Part {
    case whole
    case top
    case bottom
  }

  let part: Part
  let radius: CGFloat
  var outline = false

  func path(in rect: CGRect) -> Path {
    let rect = outline ? rect.insetBy(dx: 0.5, dy: 0.5) : rect
    let top: CGFloat = part == .bottom ? 0 : radius
    let bottom: CGFloat = part == .top ? 0 : radius
    guard outline, part != .whole else {
      return UnevenRoundedRectangle(
        topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom, topTrailingRadius: top,
        style: .continuous
      ).path(in: rect)
    }
    var path = Path()
    if part == .top {
      path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
      path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + radius))
      path.addQuadCurve(to: CGPoint(x: rect.minX + radius, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
      path.addLine(to: CGPoint(x: rect.maxX - radius, y: rect.minY))
      path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + radius), control: CGPoint(x: rect.maxX, y: rect.minY))
      path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
    } else {
      path.move(to: CGPoint(x: rect.minX, y: rect.minY))
      path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - radius))
      path.addQuadCurve(to: CGPoint(x: rect.minX + radius, y: rect.maxY), control: CGPoint(x: rect.minX, y: rect.maxY))
      path.addLine(to: CGPoint(x: rect.maxX - radius, y: rect.maxY))
      path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.maxY - radius), control: CGPoint(x: rect.maxX, y: rect.maxY))
      path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
    }
    return path
  }
}
