import SwiftUI
import TamokClient
import TamokProtocol

/// The Changes tab's "Whole PR" view (TAM-54), read-only: what the branch's commits changed since it left its
/// pull request's base (`git diff <merge-base>..HEAD` on the host). A header with the base and the counts, the
/// files (a tap scrolls to one), then every file's diff. Paths and lines are session data, shown verbatim; there
/// is no commit box here. A tap on a line comments on it, into the same review tray as the file diffs (TAM-247).
struct WholePullRequestView: View {
  let model: ChangesModel
  @State private var commentTarget: DiffLineTarget?

  private var activeDetail: SessionDetailModel? {
    SessionDetailModel.activeDetail(sessionId: model.sessionId, store: model.store)
  }

  var body: some View {
    Group {
      if let diff = model.branchDiff {
        loaded(diff)
      } else if model.isLoadingBranchDiff {
        VStack(spacing: 0) {
          ChangesScopePicker(model: model)
          ProgressView("Reading the pull request…")
            .font(.hanken(.callout))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("branch-diff-loading")
        }
      } else {
        VStack(spacing: 0) {
          ChangesScopePicker(model: model)
          EmptyStateView(
            title: "No pull request diff",
            symbol: "arrow.triangle.pull",
            message: model.branchDiffError ?? "The host did not send this branch's diff."
          )
          .frame(maxHeight: .infinity)
          .accessibilityIdentifier("branch-diff-unavailable")
        }
      }
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      DiffReviewDock(tray: model.reviewTray, detail: activeDetail)
    }
    .sheet(item: $commentTarget) { target in
      DiffCommentSheet(target: target, tray: model.reviewTray)
    }
  }

  private func loaded(_ diff: BranchDiff) -> some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          ChangesScopePicker(model: model)
          BranchDiffHeader(diff: diff, error: model.branchDiffError)
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
          if diff.files.isEmpty {
            Text("The branch has no commits of its own yet.")
              .font(.hanken(.callout))
              .foregroundStyle(Palette.inkSecondary)
              .padding(.horizontal, 16)
              .accessibilityIdentifier("branch-diff-empty")
          }
          ForEach(diff.files) { entry in
            BranchDiffFileRow(file: entry.file) {
              withAnimation(.snappy) { proxy.scrollTo(entry.id, anchor: .top) }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 6)
          }
          ForEach(diff.files) { entry in
            section(entry)
          }
          if diff.truncated {
            DiffTruncatedNote()
          }
        }
        .padding(.top, 4)
        .padding(.bottom, 16)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("branch-diff")
      }
    }
  }

  @ViewBuilder private func section(_ entry: BranchDiffFile) -> some View {
    BranchDiffSectionHeader(file: entry.file)
      .id(entry.id)
      .padding(.top, 14)
    if entry.binary {
      Text("Binary file: Tamok shows text diffs only.")
        .font(.hanken(.footnote))
        .foregroundStyle(Palette.inkSecondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
    } else {
      let maxLine = DiffLineTarget.maxLineNumber(in: entry.lines)
      DiffLines(lines: entry.lines, path: entry.file.path, tray: model.reviewTray) { line in
        commentTarget = DiffLineTarget(path: entry.file.path, line: line, maxLine: maxLine)
      }
    }
  }
}

/// "fix/login-redirect → origin/main" and "3 commits · 3 files since 9c41e07d2b6a".
private struct BranchDiffHeader: View {
  let diff: BranchDiff
  let error: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        Image(systemName: "arrow.triangle.pull")
          .font(.system(size: 13, weight: .bold))
          .foregroundStyle(Palette.inkSecondary)
          .accessibilityHidden(true)
        Text(verbatim: ChangesStyle.wholePullRequestBase(diff))
          .font(.mono(.subheadline, weight: .semibold))
          .foregroundStyle(Palette.ink)
          .lineLimit(2)
          .truncationMode(.middle)
          .accessibilityIdentifier("branch-diff-base")
      }
      Text(verbatim: ChangesStyle.wholePullRequestSummary(diff))
        .font(.hanken(.footnote, weight: .semibold))
        .foregroundStyle(Palette.ink)
        .accessibilityIdentifier("branch-diff-summary")
      Text("Committed changes only. Read-only.")
        .font(.hanken(.caption))
        .foregroundStyle(Palette.inkSecondary)
      if let error {
        Text(verbatim: error)
          .font(.hanken(.caption, weight: .medium))
          .foregroundStyle(Palette.needsYou)
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .glassSurface(radius: 14)
  }
}

/// One file in the list: status letter, path, counts; a tap scrolls to its diff.
private struct BranchDiffFileRow: View {
  let file: ChangedFile
  let open: () -> Void

  var body: some View {
    Button(action: open) {
      HStack(spacing: 8) {
        Text(verbatim: ChangesStyle.letter(file.status))
          .font(.mono(.caption, weight: .bold))
          .foregroundStyle(ChangesStyle.color(file.status))
          .frame(width: 16)
        Text(verbatim: file.path)
          .font(.mono(.footnote, weight: .semibold))
          .foregroundStyle(Palette.ink)
          .lineLimit(2)
          .truncationMode(.head)
          .frame(maxWidth: .infinity, alignment: .leading)
        Text(verbatim: ChangesStyle.counts(file))
          .font(.mono(.caption2, weight: .medium))
          .foregroundStyle(Palette.inkSecondary)
          .monospacedDigit()
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 10)
      .frame(minHeight: 44)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .glassSurface(radius: 12)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: "\(file.path), \(ChangesStyle.label(file.status))"))
    .accessibilityValue(ChangesStyle.counts(file))
    .accessibilityHint("Scrolls to its diff")
    .accessibilityIdentifier("branch-diff-file-\(file.path)")
  }
}

/// The file's name above its diff, with the old path of a rename.
private struct BranchDiffSectionHeader: View {
  let file: ChangedFile

  var body: some View {
    HStack(spacing: 6) {
      Text(verbatim: ChangesStyle.label(file.status))
        .font(.hanken(.caption, weight: .bold))
        .foregroundStyle(ChangesStyle.color(file.status))
      Text(verbatim: file.originalPath.map { "\($0) → \(file.path)" } ?? file.path)
        .font(.mono(.caption, weight: .semibold))
        .foregroundStyle(Palette.ink)
        .lineLimit(2)
        .truncationMode(.head)
      Spacer(minLength: 4)
      Text(verbatim: ChangesStyle.counts(file))
        .font(.mono(.caption2, weight: .medium))
        .foregroundStyle(Palette.inkSecondary)
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 8)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Palette.card)
    .overlay(alignment: .bottom) { Palette.hairline.frame(height: 1) }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("branch-diff-section-\(file.path)")
  }
}
