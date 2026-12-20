import SwiftUI

/// A one-line note that expands to the full text: compaction summaries and messages from other
/// sessions are context, not part of the conversation.
struct CollapsedTranscriptNote: View {
  let id: String
  let text: String
  let icon: String
  let title: String
  let action: String
  @State private var expanded = false

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Button {
        withAnimation(.snappy) { expanded.toggle() }
      } label: {
        HStack(spacing: 6) {
          Image(systemName: icon)
          Text(verbatim: title)
          Text(verbatim: "· \(expanded ? "hide" : "show") \(action)")
            .fontWeight(.semibold)
            .foregroundStyle(Palette.ink)
          Spacer(minLength: 0)
        }
        .font(.hanken(.footnote, weight: .medium))
        .foregroundStyle(Palette.inkSecondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .cardBackground(radius: 12, border: Palette.controlBorder)
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("transcript-note-\(id)")
      if expanded {
        Text(verbatim: text)
          .font(.hanken(.footnote))
          .foregroundStyle(Palette.ink)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(12)
          .cardBackground(radius: 12)
          .textSelection(.enabled)
          .accessibilityIdentifier("transcript-note-text-\(id)")
      }
    }
  }
}
