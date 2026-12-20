import SwiftUI

/// Bounded changed-file list with status badges, diff stats and reviewed marks.
struct DiffFileListView: View {
  let summary: WorktreeDiffSummary
  let selectedPath: String?
  let colorScheme: ColorScheme
  let isReviewed: (WorktreeDiffFile) -> Bool
  let onSelect: (WorktreeDiffFile) -> Void

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 1) {
        ForEach(summary.files) { file in
          fileRow(file)
        }
        if summary.truncatedFiles {
          Text(verbatim: "Showing first \(summary.files.count) of \(summary.totalFiles) changed files.")
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
      }
      .padding(.horizontal, 6)
      .padding(.vertical, 4)
    }
    .accessibilityIdentifier("inspector.changes.fileList")
  }

  private func fileRow(_ file: WorktreeDiffFile) -> some View {
    let selected = selectedPath == file.path
    return Button {
      onSelect(file)
    } label: {
      HStack(spacing: 6) {
        Text(verbatim: file.status.rawValue)
          .font(.caption2.weight(.bold).monospaced())
          .foregroundStyle(DiffInspectorPalette.statusColor(file.status, colorScheme: colorScheme))
          .frame(width: 14, alignment: .center)
          .accessibilityLabel(file.status.accessibilityName)
        VStack(alignment: .leading, spacing: 1) {
          Text(verbatim: file.displayPath)
            .font(.callout)
            .strikethrough(file.status == .deleted)
            .foregroundStyle(.primary)
            .lineLimit(1)
            .truncationMode(.middle)
          if let original = file.displayOriginalPath {
            Text(verbatim: "← \(original)")
              .font(.caption2)
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .truncationMode(.middle)
          }
        }
        Spacer(minLength: 4)
        if isReviewed(file) {
          Image(systemName: "checkmark.circle.fill")
            .font(.caption)
            .foregroundStyle(DiffInspectorPalette.addedAccent(colorScheme: colorScheme))
            .help("Reviewed")
            .accessibilityLabel("Reviewed")
        }
        diffStats(file)
      }
      .opacity(isReviewed(file) && !selected ? 0.62 : 1)
      .padding(.horizontal, 8)
      .padding(.vertical, 4)
      .background(
        selected ? WorkspaceChrome.selection.opacity(colorScheme == .light ? 0.14 : 0.18) : Color.clear,
        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  @ViewBuilder
  private func diffStats(_ file: WorktreeDiffFile) -> some View {
    if file.isBinary {
      Text("BIN")
        .font(.caption2.weight(.semibold).monospaced())
        .foregroundStyle(.secondary)
    } else if file.additions != nil || file.deletions != nil {
      HStack(spacing: 4) {
        if let added = file.additions, added > 0 {
          Text(verbatim: "+\(added)")
            .foregroundStyle(DiffInspectorPalette.addedAccent(colorScheme: colorScheme))
        }
        if let deleted = file.deletions, deleted > 0 {
          Text(verbatim: "-\(deleted)")
            .foregroundStyle(DiffInspectorPalette.removedAccent(colorScheme: colorScheme))
        }
      }
      .font(.caption2.monospacedDigit())
    }
  }
}

/// "Reviewed 3 of 10" progress for the file list, driven by the `m` / Viewed marks.
struct DiffReviewProgressBar: View {
  let reviewed: Int
  let total: Int

  var body: some View {
    HStack(spacing: 8) {
      Text(verbatim: "Reviewed \(reviewed) of \(total)")
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
      ProgressView(value: Double(reviewed), total: Double(max(total, 1)))
        .progressViewStyle(.linear)
        .controlSize(.mini)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 4)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: "Reviewed \(reviewed) of \(total) files"))
    .accessibilityIdentifier("inspector.changes.reviewedProgress")
  }
}

struct DiffActionErrorBanner: View {
  let message: String
  let dismiss: () -> Void

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
      Text(verbatim: message).foregroundStyle(.secondary).lineLimit(2)
      Spacer(minLength: 4)
      Button(action: dismiss) { Image(systemName: "xmark").font(.caption2) }
        .buttonStyle(.borderless)
        .accessibilityLabel("Dismiss")
    }
    .font(.caption)
    .padding(.horizontal, 12)
    .padding(.vertical, 4)
  }
}
