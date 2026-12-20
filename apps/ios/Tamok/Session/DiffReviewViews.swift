import SwiftUI
import UIKit

/// The floating review bar and its review sheet (TAM-247): "2 comments", Copy Comments when the session is
/// read-only, and Add to Reply. Add to Reply moves the comments into the composer draft and switches to Chat; the
/// user reviews the draft and taps Send. Nothing here writes to the session.
struct DiffReviewDock: View {
  let tray: DiffReviewTray
  let detail: SessionDetailModel?
  @State private var showsReview = false
  @State private var addAfterReview = false
  @State private var feedback: String?

  private var canCompose: Bool {
    detail?.canCompose ?? false
  }

  var body: some View {
    VStack(spacing: 0) {
      if !tray.isEmpty {
        DiffReviewBar(
          countLabel: tray.countLabel,
          canCompose: canCompose,
          feedback: feedback,
          review: { showsReview = true },
          copy: copy,
          addToReply: addToReply
        )
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .transition(.move(edge: .bottom).combined(with: .opacity))
      }
    }
    .animation(.snappy, value: tray.isEmpty)
    .task(id: feedback) {
      guard feedback != nil else { return }
      try? await Task.sleep(for: .seconds(4))
      feedback = nil
    }
    .sheet(isPresented: $showsReview, onDismiss: addIfRequested) {
      DiffReviewSheet(
        tray: tray,
        canCompose: canCompose,
        readOnlyHint: detail?.readOnlyHint ?? ReviewCommentTransfer.readOnly.failureMessage ?? "",
        copy: copy,
        addToReply: {
          addAfterReview = true
          showsReview = false
        }
      )
    }
  }

  private func addIfRequested() {
    guard addAfterReview else { return }
    addAfterReview = false
    addToReply()
  }

  private func copy() {
    let notes = tray.formattedNotes()
    guard !notes.isEmpty else { return }
    UIPasteboard.general.string = notes
    feedback = "Copied \(tray.countLabel)."
  }

  private func addToReply() {
    guard let detail else {
      feedback = ReviewCommentTransfer.readOnly.failureMessage
      return
    }
    feedback = detail.addReviewComments(from: tray).failureMessage
  }
}

/// The bar itself, on glass: the count opens the review sheet; Add to Reply is the only way the comments leave
/// the tray, and it is disabled while the session cannot take text.
struct DiffReviewBar: View {
  let countLabel: String
  let canCompose: Bool
  var feedback: String?
  let review: () -> Void
  let copy: () -> Void
  let addToReply: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if let feedback {
        Text(verbatim: feedback)
          .font(.hanken(.footnote, weight: .medium))
          .foregroundStyle(Palette.inkSecondary)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("diff-review-feedback")
      }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 8) {
          reviewButton
          Spacer(minLength: 4)
          actions
        }
        VStack(alignment: .leading, spacing: 6) {
          reviewButton
          HStack(spacing: 8) { actions }
        }
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .glassSurface(radius: 24, edge: Palette.glacier)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("diff-review-bar")
  }

  private var reviewButton: some View {
    Button(action: review) {
      Label {
        Text(verbatim: countLabel)
      } icon: {
        Image(systemName: "text.bubble.fill")
          .foregroundStyle(Palette.glacier)
      }
      .font(.hanken(.subheadline, weight: .semibold))
      .foregroundStyle(Palette.ink)
      .frame(minHeight: 44)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityHint("Review, delete or copy the comments")
    .accessibilityIdentifier("diff-review-count")
  }

  @ViewBuilder private var actions: some View {
    if !canCompose {
      Button("Copy Comments", action: copy)
        .buttonStyle(.pill(.secondary, fullWidth: false))
        .accessibilityIdentifier("diff-review-copy")
    }
    Button("Add to Reply", action: addToReply)
      .buttonStyle(.pill(.primary, fullWidth: false))
      .disabled(!canCompose)
      .accessibilityLabel(Text(verbatim: "Add \(countLabel) to reply"))
      .accessibilityIdentifier("diff-review-add")
  }
}

/// Every comment in the tray, the exact note Add to Reply will put in the composer, and Copy and Delete All.
struct DiffReviewSheet: View {
  let tray: DiffReviewTray
  let canCompose: Bool
  let readOnlyHint: String
  let copy: () -> Void
  let addToReply: () -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var confirmingClear = false

  var body: some View {
    NavigationStack {
      List {
        commentsSection
        if !tray.isEmpty {
          previewSection
          Section {
            Button("Copy Comments", systemImage: "doc.on.doc", action: copy)
              .frame(minHeight: 44)
              .accessibilityIdentifier("diff-review-sheet-copy")
            Button("Delete All Comments", systemImage: "trash", role: .destructive) { confirmingClear = true }
              .frame(minHeight: 44)
              .accessibilityIdentifier("diff-review-sheet-clear")
          }
        }
      }
      .overlay {
        if tray.isEmpty {
          ContentUnavailableView(
            "No comments",
            systemImage: "text.bubble",
            description: Text("Tap a line in a diff to comment on it.")
          )
        }
      }
      .navigationTitle("Review Comments")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Done") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Add to Reply", action: addToReply)
            .disabled(!canCompose || tray.isEmpty)
            .accessibilityIdentifier("diff-review-sheet-add")
        }
      }
      .confirmationDialog(
        "Delete all \(tray.countLabel)?", isPresented: $confirmingClear, titleVisibility: .visible
      ) {
        Button("Delete All", role: .destructive) { tray.clear() }
        Button("Cancel", role: .cancel) {}
      }
    }
    .presentationDetents([.medium, .large])
    .presentationDragIndicator(.visible)
  }

  private var commentsSection: some View {
    Section {
      ForEach(tray.comments) { comment in
        DiffReviewSheetRow(comment: comment)
          .swipeActions {
            Button("Delete", systemImage: "trash", role: .destructive) { tray.remove(id: comment.id) }
          }
      }
    } header: {
      if !tray.isEmpty {
        Text(verbatim: tray.countLabel)
      }
    } footer: {
      if !tray.isEmpty {
        Text("Swipe to delete. Tap a line in the diff to edit its comment.")
      }
    }
  }

  private var previewSection: some View {
    Section {
      Text(verbatim: tray.formattedNotes())
        .font(.mono(.caption2))
        .foregroundStyle(Palette.ink)
        .textSelection(.enabled)
        .accessibilityIdentifier("diff-review-preview")
    } header: {
      Text("Note")
    } footer: {
      Text(verbatim: canCompose
        ? "Add to Reply puts this note in the composer. You review it there and tap Send."
        : readOnlyHint)
    }
  }
}

private struct DiffReviewSheetRow: View {
  let comment: DiffReviewComment

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(verbatim: comment.locationLabel)
        .font(.mono(.caption, weight: .semibold))
        .foregroundStyle(Palette.ink)
        .lineLimit(1)
        .truncationMode(.head)
      Text(verbatim: comment.body)
        .font(.hanken(.footnote))
        .foregroundStyle(Palette.inkSecondary)
        .lineLimit(4)
    }
    .frame(minHeight: 44, alignment: .leading)
    .accessibilityElement(children: .combine)
  }
}

/// A saved comment under its diff line: tap to edit, the trash button (or the context menu) to delete.
struct DiffInlineCommentCard: View {
  let comment: DiffReviewComment
  let edit: () -> Void
  let delete: () -> Void

  private var idSuffix: String {
    "\(comment.anchor.removed ? "old" : "new")-\(comment.startLine)"
  }

  var body: some View {
    HStack(alignment: .top, spacing: 0) {
      Button(action: edit) {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Image(systemName: "text.bubble.fill")
            .font(.footnote)
            .foregroundStyle(Palette.glacier)
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: comment.body)
              .font(.hanken(.footnote))
              .foregroundStyle(Palette.ink)
              .lineLimit(6)
              .multilineTextAlignment(.leading)
            if comment.endLine > comment.startLine {
              Text(verbatim: "Lines \(comment.startLine)–\(comment.endLine)")
                .font(.hanken(.caption2, weight: .medium))
                .foregroundStyle(Palette.inkSecondary)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 12)
        .padding(.vertical, 10)
        .frame(minHeight: 44)
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(Text(verbatim: "Review comment on \(comment.locationLabel): \(comment.body)"))
      .accessibilityHint("Edits the comment")
      .accessibilityIdentifier("diff-comment-card-\(idSuffix)")

      Button(action: delete) {
        Image(systemName: "trash")
          .font(.footnote)
          .foregroundStyle(Palette.inkSecondary)
          .frame(width: 44, height: 44)
          .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(Text(verbatim: "Delete comment on line \(comment.startLine)"))
      .accessibilityIdentifier("diff-comment-card-delete-\(idSuffix)")
    }
    .glassSurface(radius: 12, edge: Palette.glacier)
    .contextMenu {
      Button("Edit Comment", systemImage: "pencil", action: edit)
      Button("Copy Comment", systemImage: "doc.on.doc") { UIPasteboard.general.string = comment.formattedMarkdown }
      Button("Delete Comment", systemImage: "trash", role: .destructive, action: delete)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 4)
  }
}
