import SwiftUI
import TamokClient
import TamokProtocol

/// One collapsed line keeps the running summary visible. Older finished work stays behind a disclosure.
struct SubagentsSection: View {
  let list: SubagentList
  @AppStorage(InboxStorageKey.subagentsExpanded) private var expanded = false
  @State private var showsFinished = false
  let open: (SubagentSummary) -> Void

  /// About four rows; longer lists scroll inside the section so the chat keeps its room.
  private static let maxListHeight: CGFloat = 236

  private var displayed: [SubagentSummary] {
    showsFinished ? list.all : list.visible
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Button {
        withAnimation(.snappy) { expanded.toggle() }
      } label: {
        header
      }
      .buttonStyle(.plain)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(SubagentStyle.summary(list.all))
      .accessibilityValue(expanded ? "Expanded" : "Collapsed")
      .accessibilityAddTraits(.isButton)
      .accessibilityIdentifier("subagents-toggle")

      if expanded {
        ScrollView {
          VStack(spacing: 6) {
            ForEach(displayed) { subagent in
              Button {
                open(subagent)
              } label: {
                SubagentRow(subagent: subagent)
              }
              .buttonStyle(.plain)
              .accessibilityIdentifier("subagent-\(subagent.id)")
            }
            if !list.olderFinished.isEmpty {
              Button(showsFinished ? "Hide finished" : "Show \(list.olderFinished.count) finished") {
                withAnimation(.snappy) { showsFinished.toggle() }
              }
              .font(.hanken(.footnote, weight: .semibold))
              .foregroundStyle(Palette.inkSecondary)
              .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
              .padding(.horizontal, 12)
              .accessibilityIdentifier("subagents-show-finished")
            }
          }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: Self.maxListHeight)
        .fixedSize(horizontal: false, vertical: displayed.count + (list.olderFinished.isEmpty ? 0 : 1) <= 3)
        .transition(.opacity.combined(with: .move(edge: .top)))
        .accessibilityIdentifier("subagents-list")
      }
    }
  }

  @ViewBuilder private var header: some View {
    if list.header == .quiet {
      HStack(spacing: 8) {
        Text(verbatim: "Subagents · \(SubagentStyle.counts(list.all))")
          .font(.hanken(.footnote, weight: .medium))
          .lineLimit(1)
        Spacer(minLength: 4)
        chevron
      }
      .foregroundStyle(Palette.inkSecondary)
      .frame(minHeight: 32)
      .contentShape(.rect)
    } else {
      HStack(spacing: 8) {
        Image(systemName: "arrow.triangle.branch")
          .font(.system(size: 12, weight: .bold))
          .foregroundStyle(list.all.contains { $0.status == .running } ? Palette.working : Palette.inkSecondary)
        Text("Subagents")
          .font(.hanken(.subheadline, weight: .bold))
          .foregroundStyle(Palette.ink)
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
        Text(verbatim: SubagentStyle.counts(list.all))
          .font(.mono(.caption, weight: .medium))
          .foregroundStyle(Palette.inkSecondary)
          .lineLimit(1)
          .truncationMode(.tail)
        Spacer(minLength: 4)
        chevron
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 10)
      .contentShape(.rect)
      .glassSurface(radius: 14)
    }
  }

  private var chevron: some View {
    Image(systemName: "chevron.down")
      .font(.system(size: 12, weight: .semibold))
      .foregroundStyle(Palette.inkTertiary)
      .rotationEffect(.degrees(expanded ? 0 : -90))
  }
}

/// One subagent: status symbol, what it was asked to do, and its live activity line (JetBrains Mono, the agent's
/// voice) or its status and age.
struct SubagentRow: View {
  let subagent: SubagentSummary

  var body: some View {
    TimelineView(.periodic(from: .now, by: 30)) { context in
      HStack(alignment: .top, spacing: 10) {
        Image(systemName: SubagentStyle.symbol(subagent.status))
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(SubagentStyle.color(subagent.status))
          .frame(width: 18)
          .padding(.top, 2)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: subagent.title)
            .font(.hanken(.subheadline, weight: .semibold))
            .foregroundStyle(Palette.ink)
            .lineLimit(1)
          HStack(spacing: 5) {
            if subagent.status == .running {
              ProgressView()
                .controlSize(.mini)
                .tint(Palette.working)
                .accessibilityHidden(true)
            }
            Text(verbatim: SubagentStyle.detail(subagent, now: context.date))
              .font(.mono(.caption))
              .foregroundStyle(detailColor)
              .lineLimit(1)
              .truncationMode(.tail)
          }
        }
        Spacer(minLength: 4)
        Image(systemName: "chevron.right")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(Palette.inkTertiary)
          .padding(.top, 4)
          .accessibilityHidden(true)
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 9)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(.rect)
      .glassSurface(
        radius: 14,
        edge: subagent.status == .running ? Palette.edgeWorking : nil,
        pulseEdge: subagent.status == .running
      )
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text(verbatim: "\(subagent.title), \(SubagentStyle.detail(subagent, now: context.date))"))
      .accessibilityValue(SubagentStyle.label(subagent.status))
    }
  }

  /// The activity line reads in the secondary ink; an ended run's status in its colour.
  private var detailColor: Color {
    subagent.status == .running ? Palette.inkSecondary : SubagentStyle.color(subagent.status)
  }
}
