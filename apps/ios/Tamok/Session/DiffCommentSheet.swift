import SwiftUI
import TamokProtocol

/// Compact sheet for writing or editing the review comment on one diff line (TAM-247). Save Comment keeps it in
/// the session's `DiffReviewTray` on the phone; nothing reaches the session until the user taps Add to Reply and
/// then Send.
struct DiffCommentSheet: View {
  let target: DiffLineTarget
  let tray: DiffReviewTray

  @Environment(\.dismiss) private var dismiss
  @State private var endLine: Int
  @State private var commentText: String
  @FocusState private var fieldFocused: Bool
  private let existing: DiffReviewComment?

  init(target: DiffLineTarget, tray: DiffReviewTray) {
    self.target = target
    self.tray = tray
    let existing = tray.comment(at: target.anchor)
    self.existing = existing
    _endLine = State(initialValue: min(max(existing?.endLine ?? target.startLine, target.startLine), target.maxLine))
    _commentText = State(initialValue: existing?.body ?? "")
  }

  private var draftComment: DiffReviewComment {
    target.comment(body: commentText, endLine: endLine, editing: existing)
  }

  private var canSave: Bool {
    !draftComment.isEmpty && (existing != nil || !tray.isFull)
  }

  var body: some View {
    NavigationStack {
      Form {
        locationSection
        commentSection
      }
      .navigationTitle(existing == nil ? "Add Comment" : "Edit Comment")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
            .accessibilityIdentifier("diff-comment-cancel")
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
          if existing != nil {
            Button("Delete Comment", systemImage: "trash", role: .destructive) { deleteAndDismiss() }
              .accessibilityIdentifier("diff-comment-delete")
          }
          Button("Save Comment") { saveAndDismiss() }
            .disabled(!canSave)
            .accessibilityIdentifier("diff-comment-save")
        }
      }
      .onAppear { fieldFocused = true }
    }
    .presentationDetents([.medium, .large])
    .presentationDragIndicator(.visible)
  }

  private var locationSection: some View {
    Section("Location") {
      Text(verbatim: draftComment.locationLabel)
        .font(.mono(.caption, weight: .semibold))
        .foregroundStyle(Palette.ink)
        .textSelection(.enabled)
        .accessibilityIdentifier("diff-comment-location")
      if let quote = DiffCommentQuote(target: target) {
        quote
      }
      if target.maxLine > target.startLine {
        Stepper(value: $endLine, in: target.startLine ... target.maxLine) {
          Text(endLine == target.startLine
            ? "Single line (\(target.startLine))"
            : "Lines \(target.startLine)–\(endLine)")
            .font(.subheadline)
        }
      }
    }
  }

  private var commentSection: some View {
    Section {
      TextField("Write a review note for the agent…", text: $commentText, axis: .vertical)
        .lineLimit(3 ... 8)
        .focused($fieldFocused)
        .accessibilityIdentifier("diff-comment-field")
    } header: {
      Text("Comment")
    } footer: {
      footer
    }
  }

  @ViewBuilder private var footer: some View {
    let count = commentText.count
    if existing == nil, tray.isFull {
      Text("You can keep up to \(DiffReviewTray.maxComments) comments. Add them to a reply or delete some first.")
    } else if count > DiffReviewComment.maxBodyCharacters - 200 {
      Text("\(min(count, DiffReviewComment.maxBodyCharacters)) / \(DiffReviewComment.maxBodyCharacters) characters")
    } else {
      Text("Kept on this phone with your other comments. Nothing is sent until you add them to a reply and tap Send.")
    }
  }

  private func saveAndDismiss() {
    guard canSave, tray.save(draftComment) else { return }
    dismiss()
  }

  private func deleteAndDismiss() {
    if let existing {
      tray.remove(id: existing.id)
    }
    dismiss()
  }
}

/// The quoted diff line in the comment sheet, marked like the diff ("+", "−" or none).
private struct DiffCommentQuote: View {
  let marker: String
  let text: String
  let color: Color

  init?(target: DiffLineTarget) {
    let text = target.snippet.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return nil }
    self.text = text
    switch target.kind {
    case .added:
      marker = "+"
      color = Palette.working
    case .removed:
      marker = "−"
      color = Palette.failed
    case .context:
      marker = " "
      color = Palette.inkTertiary
    }
  }

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Text(verbatim: marker)
        .foregroundStyle(color)
        .accessibilityHidden(true)
      Text(verbatim: text)
        .foregroundStyle(Palette.inkSecondary)
        .lineLimit(3)
    }
    .font(.mono(.caption2))
    .padding(.leading, 8)
    .overlay(alignment: .leading) { color.frame(width: 2) }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("diff-comment-quote")
  }
}
