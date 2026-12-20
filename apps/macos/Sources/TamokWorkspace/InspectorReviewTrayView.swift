import AppKit
import SwiftUI

/// Review tray displayed at the bottom of the Files and Pull Request inspectors when comments are staged.
struct InspectorReviewTrayView: View {
  let workspace: Workspace
  let tray: InspectorDiffCommentTray
  @State private var feedback: String?

  var body: some View {
    if !tray.isEmpty {
      Divider()
      VStack(alignment: .leading, spacing: 8) {
        headerRow
        commentList
        actionRow
        if let feedback {
          Text(verbatim: feedback)
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
      }
      .padding(10)
      .background(.black.opacity(0.18))
      .accessibilityIdentifier("inspector.review.tray")
    }
  }

  private var headerRow: some View {
    HStack(spacing: 6) {
      Label("Review Notes", systemImage: "text.bubble")
        .font(.caption.weight(.semibold))
      Text(verbatim: "\(tray.count)")
        .font(.caption2.weight(.semibold).monospacedDigit())
        .padding(.horizontal, 6)
        .padding(.vertical, 1)
        .background(.white.opacity(0.12), in: Capsule())
      Spacer()
      Button("Clear") {
        tray.clear()
        feedback = nil
      }
      .buttonStyle(.borderless)
      .font(.caption)
      .foregroundStyle(.secondary)
    }
  }

  private var commentList: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 6) {
        ForEach(tray.comments) { comment in
          HStack(alignment: .top, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
              Text(verbatim: comment.locationLabel)
                .font(.system(.caption2, design: .monospaced).weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)
              Text(verbatim: comment.body)
                .font(.caption)
                .foregroundStyle(.secondary)
                .strikethrough(comment.isResolved)
                .lineLimit(2)
            }
            .opacity(comment.isResolved ? 0.55 : 1)
            Spacer(minLength: 4)
            Button {
              tray.setResolved(id: comment.id, !comment.isResolved)
            } label: {
              Image(systemName: comment.isResolved ? "checkmark.circle.fill" : "checkmark.circle")
                .font(.caption2)
            }
            .buttonStyle(.borderless)
            .help(comment.isResolved ? "Reopen Comment" : "Resolve Comment")
            .accessibilityLabel(comment.isResolved ? "Reopen Comment" : "Resolve Comment")
            Button {
              tray.remove(id: comment.id)
            } label: {
              Image(systemName: "xmark")
                .font(.caption2)
            }
            .buttonStyle(.borderless)
            .help("Delete Comment")
            .accessibilityLabel("Delete Comment")
          }
        }
      }
    }
    .frame(maxHeight: 110)
  }

  private var actionRow: some View {
    HStack(spacing: 6) {
      Button("Copy Review Notes") {
        let notes = tray.formattedNotes()
        guard !notes.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(notes, forType: .string)
        feedback = "Copied \(tray.openCount) open note\(tray.openCount == 1 ? "" : "s")."
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .accessibilityIdentifier("inspector.review.copy")

      Button("Insert into Active Terminal") {
        if workspace.insertReviewNotesIntoActiveTerminal(tray) {
          feedback = "Inserted into active terminal (not submitted)."
        } else {
          feedback = "Focus a local terminal first."
        }
      }
      .buttonStyle(.borderedProminent)
      .controlSize(.small)
      .accessibilityIdentifier("inspector.review.insert")
    }
  }
}
