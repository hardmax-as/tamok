import SwiftUI
import TamokClient
import TamokProtocol

struct ModelPickerChip: View {
  @Environment(HostStore.self) private var host: HostStore?
  @Environment(\.dynamicTypeSize) private var typeSize
  let session: SessionSummary
  /// Beside the field: the name shows in full or not at all, never cut short.
  var compact = false
  var open: () -> Void

  var body: some View {
    let identity = AgentIdentity(session: session)
    let label = ComposerModelLabel(agent: session.agent, model: session.model)
    Button(action: open) {
      HStack(spacing: 4) {
        AgentMarkImage(mark: identity.mark, installed: host?.agentMarks[identity.mark])
          .dynamicTypeSize(...DynamicTypeSize.large)
          .accessibilityHidden(true)
        RoomToSpare {
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 3) {
              modelName(label)
              if let effort = label.effort {
                Text("·")
                effortText(effort)
              }
            }
            .fixedSize()
            if compact {
              stacked(label).fixedSize()
              Color.clear.frame(width: 0, height: 0)
            } else {
              stacked(label)
            }
          }
        }
        if let scheduled = session.model?.scheduled, scheduled.status != .applied {
          ScheduledSwitchBadge(scheduled: scheduled, compact: compact)
        } else if session.model?.pendingChange != nil {
          Image(systemName: "clock").font(.caption2)
        }
      }
      .font(.hanken(.caption, weight: .semibold))
      .foregroundStyle(Palette.ink)
      .padding(.horizontal, 5)
      .frame(minWidth: 44, minHeight: 44)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityLabel("\(identity.name) model and effort")
    .accessibilityValue([
      label.title, label.effort, session.model?.pendingChange == nil ? nil : "Change pending",
      session.model?.scheduled.flatMap(ScheduledSwitchBadge.spoken),
    ].compactMap(\.self).joined(separator: " · "))
    .accessibilityShowsLargeContentViewer {
      Text(verbatim: [label.identifier ?? "Model unknown", label.effort].compactMap(\.self).joined(separator: " · "))
    }
    .accessibilityHint("Show model and effort")
    .accessibilityIdentifier("session-model-chip")
  }

  private func stacked(_ label: ComposerModelLabel) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      modelName(label)
      if let effort = label.effort {
        effortText(effort)
      }
    }
  }

  private func modelName(_ label: ComposerModelLabel) -> some View {
    Text(verbatim: label.title)
      .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
      .truncationMode(.middle)
  }

  private func effortText(_ effort: String) -> some View {
    Text(verbatim: effort).font(.mono(.caption)).foregroundStyle(Palette.inkSecondary)
  }
}

/// The switch waiting for the end of the turn ("→ opus · xhigh after this turn"), or one the host dropped. The chip
/// opens the sheet, where it is cancelled or dismissed.
struct ScheduledSwitchBadge: View {
  let scheduled: ScheduledModelSwitch
  var compact = false

  var body: some View {
    HStack(spacing: 3) {
      Image(systemName: scheduled.status == .dropped ? "exclamationmark.circle" : "arrow.right.circle")
        .font(.caption2)
      if !compact || scheduled.status != .dropped {
        ViewThatFits(in: .horizontal) {
          Text(verbatim: full).fixedSize()
          Text(verbatim: scheduled.plan.summary).fixedSize()
          Color.clear.frame(width: 0, height: 0)
        }
      }
    }
    .font(.mono(.caption2))
    .foregroundStyle(Palette.inkSecondary)
    .accessibilityHidden(true)
    .accessibilityIdentifier("session-model-scheduled")
  }

  private var full: String {
    scheduled.status == .dropped ? "switch not applied" : "\(scheduled.plan.summary) after this turn"
  }

  static func spoken(_ scheduled: ScheduledModelSwitch) -> String? {
    switch scheduled.status {
    case .waiting, .applying: "\(scheduled.plan.summary) after this turn"
    case .dropped: "Switch to \(scheduled.plan.summary) not applied"
    case .applied: nil
    }
  }
}

/// `ViewThatFits` chooses when it is measured and again when it is placed. A width rounded to the screen's pixels in
/// between can make it drop what it was measured with, so this always offers it a point more than there is.
private struct RoomToSpare: Layout {
  private func offer(_ width: CGFloat?, _ height: CGFloat?) -> ProposedViewSize {
    ProposedViewSize(width: width.map { $0 + 1 }, height: height)
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
    subviews.first?.sizeThatFits(offer(proposal.width, proposal.height)) ?? .zero
  }

  func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
    subviews.first?.place(at: bounds.origin, proposal: offer(bounds.width, bounds.height))
  }
}
