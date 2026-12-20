import SwiftUI
import TamokClient
import TamokProtocol

/// The live activity line under a row's status (TAM-16): a spinner while the agent works, then the line
/// the host composed ("$ pnpm test", "awaiting permission · Run tests"), in JetBrains Mono, the agent's voice.
/// A line that waits for you is ember.
struct ActivityLineView: View {
  let sessionId: String
  let line: String
  let state: SessionState

  var body: some View {
    let plainLine = PlainText.preview(line)
    HStack(spacing: 6) {
      if state == .working {
        ProgressView()
          .controlSize(.mini)
          .tint(Palette.working)
          .accessibilityHidden(true)
      } else {
        Image(systemName: "hourglass")
          .font(.system(size: 10, weight: .semibold))
          .foregroundStyle(Palette.needsYou)
          .accessibilityHidden(true)
      }
      Text(verbatim: plainLine)
        .font(.mono(.caption))
        .foregroundStyle(waitsForYou ? Palette.needsYou : Palette.inkSecondary)
        .lineLimit(1)
        .truncationMode(.tail)
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel(Text(verbatim: plainLine))
    .accessibilityIdentifier("activity-\(sessionId)")
  }

  private var waitsForYou: Bool {
    if case .needsYou = state {
      return true
    }
    return false
  }
}

/// Compact CPU and memory readout on an inbox session card (TAM-137). Observes only this session's
/// `SessionResourceEntry`, so 5-second resource refreshes redraw this label and nothing around it.
/// Renders nothing when no readable process sample is present.
struct SessionRowResources: View {
  let sessionId: String
  let entry: SessionResourceEntry
  var inline = false
  @Environment(\.locale) private var locale

  var body: some View {
    if let usage = entry.usage, usage.processes > usage.unreadable {
      let text = Self.label(for: usage, locale: locale)
      Group {
        if inline {
          HStack(spacing: 4) {
            Text(verbatim: "·")
              .foregroundStyle(Palette.inkTertiary)
              .accessibilityHidden(true)
            Image(systemName: "cpu")
              .font(.system(size: 9, weight: .semibold))
              .accessibilityHidden(true)
            Text(verbatim: text)
              .lineLimit(1)
              .fixedSize(horizontal: true, vertical: false)
          }
        } else {
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
              Image(systemName: "cpu")
                .font(.system(size: 9, weight: .semibold))
                .accessibilityHidden(true)
              Text(verbatim: text)
                .fixedSize()
            }
            VStack(alignment: .leading, spacing: 0) {
              Text(verbatim: "CPU \(usage.cpuPercent.map(ResourceText.cpu) ?? ResourceText.unknownCPU)")
              Text(verbatim: ResourceText.memory(usage.memoryBytes, locale: locale))
              if usage.unreadable > 0 {
                Text("Partial")
              }
            }
          }
          .padding(.top, 1)
        }
      }
      .font(.mono(.caption2, weight: .medium))
      .foregroundStyle(Palette.inkSecondary)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text(verbatim: ResourceText.spoken(usage, locale: locale)))
      .accessibilityIdentifier("row-resources-\(sessionId)")
    }
  }

  nonisolated static func label(for usage: SessionResourceUsage, locale: Locale = .autoupdatingCurrent) -> String {
    let cpu = usage.cpuPercent.map(ResourceText.cpu) ?? ResourceText.unknownCPU
    let memory = ResourceText.memory(usage.memoryBytes, locale: locale)
    return "\(cpu) · \(memory)"
  }
}
