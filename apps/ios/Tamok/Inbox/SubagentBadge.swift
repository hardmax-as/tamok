import SwiftUI
import TamokProtocol

/// "⑂ 2 running" on a parent's inbox row while any of its subagents run (TAM-47): aurora green, JetBrains Mono.
struct SubagentBadge: View {
  let sessionId: String
  let running: Int

  var body: some View {
    HStack(spacing: 3) {
      Image(systemName: "arrow.triangle.branch")
        .font(.system(size: 9, weight: .bold))
      Text(verbatim: SubagentStyle.badge(running: running))
        .monospacedDigit()
    }
    .font(.mono(.caption2, weight: .semibold))
    .foregroundStyle(Palette.working)
    .padding(.horizontal, 6)
    .padding(.vertical, 2)
    .background(Palette.subagentBadgeFill, in: .capsule)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(SubagentStyle.badgeAccessibility(running: running))
    .accessibilityIdentifier("subagents-\(sessionId)")
  }
}
