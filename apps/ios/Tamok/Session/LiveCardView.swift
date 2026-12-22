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
/// blinks while the agent writes. A long reply shows its newest lines (`NewestLines`), so the card stays within the
/// screen while the reply grows; the transcript gets all of it. VoiceOver reads the whole reply, without the caret.
private struct StreamingReplyText: View {
  static let maxLines = 6
  static let caret = " ▍"
  let reply: LiveReply
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @State private var caretOn = true
  @State private var cache = NewestLinesCache()

  var body: some View {
    let prefix = reply.truncated ? NewestLines.ellipsis : ""
    // A tail far longer than the card holds measures the same as the whole reply.
    let measured = reply.text.count > NewestLines.maxTail
      ? NewestLines.ellipsis + reply.text.suffix(NewestLines.maxTail)
      : prefix + reply.text
    // The height limit: six lines of the oldest and of the newest text, so a taller glyph from another font
    // (emoji, CJK) at either end counts.
    let newest = NewestLines.ellipsis + reply.text.suffix(NewestLines.newestSample)
    NewestLinesLayout {
      line(measured).lineLimit(Self.maxLines).truncationMode(.head).hidden()
      line(newest).lineLimit(Self.maxLines).truncationMode(.head).hidden()
      line(measured).hidden()
      GeometryReader { proxy in
        shown(width: proxy.size.width, prefix: prefix, measured: measured)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
          .clipped()
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: prefix + reply.text))
    .accessibilityAddTraits(.isStaticText)
    .accessibilityIdentifier("live-card-reply")
    .task {
      while !Task.isCancelled {
        try? await Task.sleep(for: .milliseconds(530))
        caretOn.toggle()
      }
    }
  }

  /// The whole reply when it fits; otherwise the longest of the starts Core Text suggests that SwiftUI fits in
  /// `maxLines` lines. The last resort, when none fits the height, is the shortest start cut to `maxLines` lines.
  private func shown(width: CGFloat, prefix: String, measured: String) -> some View {
    let starts = cache.starts(for: NewestLinesRequest(
      text: reply.text, prefix: prefix, suffix: Self.caret, lines: Self.maxLines, width: width, size: dynamicTypeSize
    ))
    return ViewThatFits(in: .vertical) {
      line(measured)
      ForEach(starts, id: \.self) { start in
        line(NewestLines.ellipsis + reply.text[start...])
      }
      line(starts.last.map { NewestLines.ellipsis + reply.text[$0...] } ?? measured)
        .lineLimit(Self.maxLines).truncationMode(.head)
    }
  }

  private func line(_ text: String) -> some View {
    let caret = Text(verbatim: Self.caret).foregroundStyle(caretOn ? Palette.working : .clear)
    return Text("\(Text(verbatim: text))\(caret)")
      .font(.hanken(.callout))
      .foregroundStyle(Palette.ink)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}
