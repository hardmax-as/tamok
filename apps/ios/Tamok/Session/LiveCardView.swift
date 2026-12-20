import SwiftUI
import TamokClient

/// The live card at the bottom of the chat while the agent works (TAM-16): the agent's activity line, the reply
/// as it streams (TAM-44), and the last screen lines above its prompt, because the agents write only finished
/// messages to their transcripts.
/// A glass card with the green working edge; screen lines in JetBrains Mono. Collapsed by default (design decision,
/// 2026-11-28): the activity line, plus the streaming reply when there is one (it is the conversation, as
/// plain text with a blinking caret, and the final transcript message replaces it); a tap shows the screen
/// lines, and the choice is remembered. All text is untrusted and shown verbatim.
struct LiveCardView: View {
  let tail: LiveScreenTail
  let identity: AgentIdentity
  var reply: LiveReply?
  @AppStorage(InboxStorageKey.liveCardExpanded) private var expanded = false
  private var collapsed: Bool {
    !expanded
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Button {
        withAnimation(.snappy) { expanded.toggle() }
      } label: {
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 8) {
            AgentIdentityLabel(identity: identity)
            Spacer(minLength: 4)
            Text("Live")
              .font(.hanken(.caption2, weight: .bold))
              .foregroundStyle(Palette.working)
            Image(systemName: collapsed ? "chevron.down" : "chevron.up")
              .font(.system(size: 11, weight: .semibold))
              .foregroundStyle(Palette.inkTertiary)
          }
          Text(verbatim: tail.activity ?? "Working…")
            .font(.hanken(.footnote, weight: .semibold))
            .foregroundStyle(Palette.ink)
            .lineLimit(2)
            .accessibilityIdentifier("live-card-activity")
        }
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("live-card-toggle")
      .accessibilityHint(collapsed ? "Shows the agent's screen" : "Hides the agent's screen")
      if let reply {
        StreamingReplyText(reply: reply)
      }
      if !collapsed {
        Group {
          if tail.lines.isEmpty {
            Text("Waiting for output…")
              .font(.hanken(.caption))
              .foregroundStyle(Palette.inkSecondary)
          } else {
            VStack(alignment: .leading, spacing: 2) {
              ForEach(Array(tail.lines.enumerated()), id: \.offset) { _, line in
                Text(verbatim: line)
                  .font(.mono(.caption2))
                  .foregroundStyle(Palette.ink)
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .fixedSize(horizontal: false, vertical: true)
              }
            }
          }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("live-card-lines")
        .transition(.opacity)
      }
    }
    .padding(12)
    .glassSurface(radius: 18, edge: Palette.edgeWorking, pulseEdge: true)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("live-card")
  }
}

/// The streaming reply: plain text (never Markdown), "…" in front when its start is cut, and a caret that
/// blinks while the agent writes. The caret is decoration, so VoiceOver reads only the text.
private struct StreamingReplyText: View {
  static let maxLines = 6
  let reply: LiveReply
  @State private var caretOn = true

  var body: some View {
    let text = (reply.truncated ? "… " : "") + reply.text
    let caret = Text(verbatim: " ▍").foregroundStyle(caretOn ? Palette.working : .clear)
    // The newest lines, so the card stays within the screen while the reply grows; the transcript gets all of it.
    Text("\(Text(verbatim: text))\(caret)")
      .font(.hanken(.callout))
      .foregroundStyle(Palette.ink)
      .lineLimit(Self.maxLines)
      .truncationMode(.head)
      .frame(maxWidth: .infinity, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
      .accessibilityLabel(Text(verbatim: text))
      .accessibilityIdentifier("live-card-reply")
      .task {
        while !Task.isCancelled {
          try? await Task.sleep(for: .milliseconds(530))
          caretOn.toggle()
        }
      }
  }
}
