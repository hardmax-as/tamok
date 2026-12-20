import SwiftUI
import TamokClient

/// The mark is decorative. The adjacent text gives VoiceOver the same name and model seen on screen.
struct AgentIdentityLabel: View {
  let identity: AgentIdentity
  @Environment(HostStore.self) private var host: HostStore?

  var body: some View {
    HStack(spacing: 6) {
      AgentMarkImage(mark: identity.mark, installed: host?.agentMarks[identity.mark])
      Text(verbatim: identity.label)
        .font(.hanken(.footnote, weight: .semibold))
        .foregroundStyle(Palette.ink)
        .fixedSize(horizontal: false, vertical: true)
    }
    .accessibilityElement(children: .combine)
  }
}
