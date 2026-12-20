import SwiftUI
import TamokClient
import TamokProtocol

/// On-demand Git worktree storage inspection and safe remote deletion for one host.
/// Never scans in the background; every deletion requires explicit confirmation.
struct WorktreeCleanupView: View {
  let host: HostLink
  @State private var report: WorktreeCleanupReport?
  @State private var isLoading = false
  @State private var isBulkDeleting = false
  @State private var errorMessage: String?
  @State private var statusBanner: String?
  @State private var pendingDelete: WorktreeCleanupItem?
  @State private var confirmBulkSafeDelete = false

  var body: some View {
    Form {
      summarySection
      statusSections
      reportSections
    }
    .settingsStyle()
    .navigationTitle("Worktree Cleanup")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Button {
          Task { await scan() }
        } label: {
          if isLoading {
            ProgressView()
          } else {
            Label("Rescan", systemImage: "arrow.clockwise")
          }
        }
        .disabled(isLoading || isBulkDeleting)
        .accessibilityIdentifier("worktree-cleanup-rescan")
      }
    }
    .task(id: host.store.connection.isLive) {
      if host.store.connection.isLive, report == nil {
        await scan()
      }
    }
    .refreshable { await scan() }
    .sheet(item: $pendingDelete) { item in
      WorktreeDeleteSheet(host: host, item: item) { deletedPath in
        removeFromReport(path: deletedPath)
        statusBanner = "Removed \(item.displayBranch)."
      }
    }
    .confirmationDialog(
      "Clean Safe Worktrees?",
      isPresented: $confirmBulkSafeDelete,
      titleVisibility: .visible
    ) {
      if let safe = report?.safeToCleanItems, !safe.isEmpty {
        Button("Delete \(safe.count) Safe \(safe.count == 1 ? "Worktree" : "Worktrees")", role: .destructive) {
          Task { await deleteSafeWorktrees(safe) }
        }
        .accessibilityIdentifier("worktree-cleanup-bulk-confirm")
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      if let report {
        let count = report.safeToCleanItems.count
        let space = Self.formatBytes(report.safeToCleanBytes)
        Text(
          "Deletes \(count) merged, clean \(count == 1 ? "worktree" : "worktrees") on \(host.name) "
            + "and reclaims \(space). Default checkouts and active sessions are never touched."
        )
      }
    }
    .accessibilityIdentifier("worktree-cleanup-view")
  }

  @ViewBuilder
  private var statusSections: some View {
    if let errorMessage {
      Section {
        Text(verbatim: errorMessage)
          .font(.hanken(.footnote))
          .foregroundStyle(Palette.failed)
      }
      .listRowBackground(Palette.card)
    }
    if let statusBanner {
      Section {
        Text(verbatim: statusBanner)
          .font(.hanken(.footnote))
          .foregroundStyle(Palette.done)
      }
      .listRowBackground(Palette.card)
    }
  }

  @ViewBuilder
  private var reportSections: some View {
    if let report {
      if report.items.isEmpty {
        Section {
          Text("No Git worktrees were found in this Mac's repository catalog.")
            .font(.hanken(.subheadline))
            .foregroundStyle(Palette.inkSecondary)
        }
        .listRowBackground(Palette.card)
      } else {
        worktreeSection(
          title: "Safe to Clean",
          footer: "Merged pull request, clean Git status, and no open terminals.",
          items: report.safeToCleanItems,
          sectionId: "safe"
        )
        worktreeSection(
          title: "Other Worktrees",
          footer: "Review uncommitted changes before deleting.",
          items: report.otherRemovableItems,
          sectionId: "other"
        )
        worktreeSection(
          title: "Protected",
          footer: "Default checkouts and worktrees with running agents or open terminals cannot be deleted.",
          items: report.protectedItems,
          sectionId: "protected"
        )
      }
    }
  }

  private var summarySection: some View {
    Section {
      if isLoading, report == nil {
        HStack(spacing: 10) {
          ProgressView()
          Text("Scanning worktrees on \(host.name)…")
            .font(.hanken(.subheadline))
            .foregroundStyle(Palette.inkSecondary)
        }
      } else if let report {
        summaryMetrics(for: report)
      } else {
        Text("Connect to \(host.name) to inspect Git worktree storage.")
          .font(.hanken(.subheadline))
          .foregroundStyle(Palette.inkSecondary)
      }
    } header: {
      Text(host.name)
    } footer: {
      if let report {
        let updated = report.scannedAt.formatted(date: .omitted, time: .shortened)
        Text(
          report.truncated
            ? "Scanned at \(updated). Showing the first \(WorktreeCleanupReport.maxItems) worktrees."
            : "Scanned on demand at \(updated). No background polling."
        )
      }
    }
    .listRowBackground(Palette.card)
  }

  @ViewBuilder
  private func summaryMetrics(for report: WorktreeCleanupReport) -> some View {
    LabeledContent("Cataloged worktrees") {
      Text(verbatim: "\(report.items.count)")
        .monospacedDigit()
        .foregroundStyle(Palette.ink)
    }
    LabeledContent("Disk usage") {
      Text(verbatim: Self.formatBytes(report.totalDiskBytes))
        .monospacedDigit()
        .foregroundStyle(Palette.ink)
    }
    if !report.safeToCleanItems.isEmpty {
      let count = report.safeToCleanItems.count
      LabeledContent("Safe to reclaim") {
        Text(verbatim: "\(count) · \(Self.formatBytes(report.safeToCleanBytes))")
          .monospacedDigit()
          .foregroundStyle(Palette.done)
      }
      Button(role: .destructive) {
        confirmBulkSafeDelete = true
      } label: {
        if isBulkDeleting {
          HStack(spacing: 8) {
            ProgressView()
            Text("Cleaning safe worktrees…")
          }
        } else {
          Label("Clean \(count) Safe \(count == 1 ? "Worktree" : "Worktrees")…", systemImage: "trash")
        }
      }
      .disabled(isBulkDeleting || isLoading)
      .accessibilityIdentifier("worktree-cleanup-bulk-button")
    }
  }

  @ViewBuilder
  private func worktreeSection(
    title: String,
    footer: String,
    items: [WorktreeCleanupItem],
    sectionId: String
  ) -> some View {
    if !items.isEmpty {
      Section {
        ForEach(items) { item in
          WorktreeCleanupRow(item: item) { pendingDelete = item }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
              if item.canDelete {
                Button(role: .destructive) { pendingDelete = item } label: {
                  Label("Delete", systemImage: "trash")
                }
              }
            }
        }
      } header: {
        Text(verbatim: "\(title) (\(items.count))")
      } footer: {
        Text(footer)
      }
      .listRowBackground(Palette.card)
      .accessibilityIdentifier("worktree-section-\(sectionId)")
    }
  }
}

extension WorktreeCleanupView {
  func scan() async {
    guard !isLoading else { return }
    isLoading = true
    errorMessage = nil
    defer { isLoading = false }
    do {
      report = try await host.client.readWorktreeCleanup()
    } catch {
      errorMessage = error.message
    }
  }

  func deleteSafeWorktrees(_ items: [WorktreeCleanupItem]) async {
    isBulkDeleting = true
    errorMessage = nil
    statusBanner = nil
    defer { isBulkDeleting = false }

    var removedCount = 0
    var reclaimedBytes: UInt64 = 0
    var failures: [String] = []
    for item in items {
      do {
        try await host.client.removeWorktree(
          repositoryRoot: item.repositoryRoot,
          path: item.path,
          confirmDirty: false
        )
        removeFromReport(path: item.path)
        removedCount += 1
        reclaimedBytes &+= item.diskBytes
      } catch {
        failures.append("\(item.displayBranch): \(error.message)")
      }
    }
    if removedCount > 0 {
      statusBanner = "Removed \(removedCount) \(removedCount == 1 ? "worktree" : "worktrees") "
        + "(\(Self.formatBytes(reclaimedBytes)))."
    }
    if !failures.isEmpty {
      errorMessage = failures.joined(separator: "\n")
    }
  }

  func removeFromReport(path: String) {
    guard var current = report else { return }
    current.items.removeAll { $0.path == path }
    report = current
  }

  static func formatBytes(_ bytes: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(min(bytes, UInt64(Int64.max))), countStyle: .file)
  }
}
