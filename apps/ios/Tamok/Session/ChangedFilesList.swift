import SwiftUI
import TamokClient
import TamokProtocol

/// The changed files (TAM-23): a tick per file for the commit box, the status letter, the path and the line
/// counts. Tapping the path opens the file's diff; tapping the tick only ticks.
struct ChangedFilesList: View {
  @Bindable var model: ChangesModel
  let changes: WorktreeChanges

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text("Files")
          .font(.hanken(.subheadline, weight: .bold))
          .foregroundStyle(Palette.ink)
        Spacer()
        if !changes.files.isEmpty {
          Button(model.allTicked ? "Untick all" : "Tick all") { model.toggleAll() }
            .font(.hanken(.footnote, weight: .semibold))
            .foregroundStyle(Palette.ink)
            .accessibilityIdentifier("changes-tick-all")
        }
      }
      if changes.files.isEmpty {
        Text("Nothing to commit. The worktree is clean.")
          .font(.hanken(.callout))
          .foregroundStyle(Palette.inkSecondary)
          .accessibilityIdentifier("changes-clean")
      }
      ForEach(changes.files) { file in
        ChangedFileRow(
          file: file,
          ticked: model.isTicked(file.path),
          toggle: { model.toggle(file.path) },
          open: { model.open(file) }
        )
      }
    }
  }
}

private struct ChangedFileRow: View {
  let file: ChangedFile
  let ticked: Bool
  let toggle: () -> Void
  let open: () -> Void

  var body: some View {
    HStack(spacing: 0) {
      Button(action: toggle) {
        Image(systemName: ticked ? "checkmark.square.fill" : "square")
          .font(.system(size: 20, weight: .regular))
          .foregroundStyle(ticked ? Palette.ink : Palette.inkTertiary)
          .frame(width: 44, height: 44)
          .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(Text(verbatim: "Tick \(file.path)"))
      .accessibilityValue(ticked ? "Ticked" : "Not ticked")
      .accessibilityIdentifier("changes-tick-\(file.path)")

      Button(action: open) {
        HStack(spacing: 8) {
          Text(verbatim: ChangesStyle.letter(file.status))
            .font(.mono(.caption, weight: .bold))
            .foregroundStyle(ChangesStyle.color(file.status))
            .frame(width: 16)
          VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: (file.path as NSString).lastPathComponent)
              .font(.mono(.footnote, weight: .semibold))
              .foregroundStyle(Palette.ink)
              .lineLimit(1)
            Text(verbatim: directory)
              .font(.mono(.caption2))
              .foregroundStyle(Palette.inkSecondary)
              .lineLimit(1)
              .truncationMode(.head)
          }
          Spacer(minLength: 4)
          Text(verbatim: ChangesStyle.counts(file))
            .font(.mono(.caption2, weight: .medium))
            .foregroundStyle(Palette.inkSecondary)
            .monospacedDigit()
          Image(systemName: "chevron.right")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Palette.inkTertiary)
        }
        .padding(.trailing, 12)
        .padding(.vertical, 8)
        .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text(verbatim: "\(file.path), \(ChangesStyle.label(file.status))"))
      .accessibilityValue(ChangesStyle.counts(file))
      .accessibilityHint("Shows the diff")
      .accessibilityIdentifier("changes-file-\(file.path)")
    }
    .glassSurface(radius: 12, edge: file.status == .conflicted ? Palette.edgeNeedsYou : nil)
  }

  /// "src/auth" or the old path of a rename ("from src/old.ts").
  private var directory: String {
    if let original = file.originalPath {
      return "from \(original)"
    }
    let folder = (file.path as NSString).deletingLastPathComponent
    return folder.isEmpty ? "top level" : folder
  }
}

/// The commit box (TAM-23): the message, Commit with the number of ticked files, and Push as its own tap.
struct CommitBox: View {
  @Bindable var model: ChangesModel
  let changes: WorktreeChanges
  @FocusState private var focused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let error = model.errorMessage {
        HStack(alignment: .top, spacing: 6) {
          Image(systemName: "exclamationmark.triangle.fill")
            .foregroundStyle(Palette.needsYou)
          Text(verbatim: error)
            .font(.hanken(.footnote))
            .foregroundStyle(Palette.ink)
          Spacer(minLength: 4)
          Button("Dismiss") { model.dismissError() }
            .font(.hanken(.footnote, weight: .semibold))
            .foregroundStyle(Palette.ink)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("changes-error")
      } else if let result = model.lastResult {
        Text(verbatim: result)
          .font(.hanken(.footnote, weight: .medium))
          .foregroundStyle(Palette.inkSecondary)
          .accessibilityIdentifier("changes-result")
      }
      if let note = model.untickedNote {
        Label {
          Text(verbatim: note)
        } icon: {
          Image(systemName: "arrow.triangle.2.circlepath")
        }
        .font(.hanken(.footnote))
        .foregroundStyle(Palette.ink)
        .accessibilityIdentifier("changes-unticked")
      }
      if let version = model.requiredUpdate {
        UpdateRequiredBar(version: version)
      } else {
        fields
      }
    }
    .padding(.horizontal, 16)
    .padding(.top, 10)
    .padding(.bottom, 8)
    .background(Palette.page)
    .overlay(alignment: .top) { Palette.hairline.frame(height: 1) }
  }

  @ViewBuilder private var fields: some View {
    TextField("Commit message", text: $model.message, axis: .vertical)
      .lineLimit(1 ... 4)
      .font(.hanken(.body))
      .focused($focused)
      .padding(.horizontal, 14)
      .padding(.vertical, 10)
      .cardBackground(radius: 14, border: Palette.controlBorder)
      .accessibilityIdentifier("commit-message")
    HStack(spacing: 10) {
      Button {
        focused = false
        Task { await model.requestCommit() }
      } label: {
        Label(commitTitle, systemImage: model.isCommitting ? "hourglass" : "checkmark")
      }
      .buttonStyle(.pill(.primary))
      .disabled(!model.canCommit)
      .accessibilityIdentifier("commit-button")
      Button {
        Task { await model.requestPush() }
      } label: {
        Label(pushTitle, systemImage: model.isPushing ? "hourglass" : "arrow.up")
      }
      .buttonStyle(.pill(.secondary, fullWidth: false))
      .disabled(!model.canPush)
      .accessibilityIdentifier("push-button")
    }
  }

  private var commitTitle: String {
    let count = model.tickedPaths.count
    return count == 0 ? "Commit" : count == 1 ? "Commit 1 file" : "Commit \(count) files"
  }

  private var pushTitle: String {
    guard let ahead = changes.upstream?.ahead, ahead > 0 else { return "Push" }
    return "Push \(ahead)"
  }
}
