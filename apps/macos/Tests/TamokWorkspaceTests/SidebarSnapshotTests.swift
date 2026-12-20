import AppKit
import SwiftUI
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// Renders the sidebar rows offscreen from synthetic checkouts for PR screenshots. Runs only when
/// `TAMOK_SNAPSHOT_DIR` names an output folder; no window opens.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct SidebarSnapshotTests {
  nonisolated static let output = ProcessInfo.processInfo.environment["TAMOK_SNAPSHOT_DIR"]

  private let trees = [
    WorktreeEntry(path: "/dev/sample-app", branch: "main", isMain: true),
    WorktreeEntry(path: "/dev/sample-app-chore-public-prep", branch: "chore/public-prep", isMain: false),
    WorktreeEntry(path: "/dev/sample-app-feat-live-draft", branch: "feat/live-draft", isMain: false),
    WorktreeEntry(path: "/dev/sample-app-feat-navigation", branch: "feat/persistent-navigation", isMain: false),
    WorktreeEntry(path: "/dev/sample-app-fix-hook-auth", branch: "fix/hook-auth", isMain: false),
    WorktreeEntry(path: "/dev/sample-app-fix-readonly", branch: "fix/readonly-conversation", isMain: false),
    WorktreeEntry(path: "/dev/sample-app-integration", branch: "integration", isMain: false),
  ]

  private func status(_ path: String) -> WorktreeRowStatus {
    switch path {
    case "/dev/sample-app": WorktreeRowStatus(changes: LineChanges(added: 3838, removed: 232))
    case "/dev/sample-app-chore-public-prep":
      WorktreeRowStatus(pullRequest: PullRequestBadge(number: 38, state: .open, checks: .passing))
    case "/dev/sample-app-feat-live-draft":
      WorktreeRowStatus(pullRequest: PullRequestBadge(number: 152, state: .open, checks: .pending), agents: [.claude])
    case "/dev/sample-app-feat-navigation":
      WorktreeRowStatus(pullRequest: PullRequestBadge(number: 132, state: .open, checks: .failing), agents: [.codex])
    case "/dev/sample-app-fix-hook-auth":
      WorktreeRowStatus(pullRequest: PullRequestBadge(number: 117, state: .merged, checks: .passing))
    case "/dev/sample-app-fix-readonly":
      WorktreeRowStatus(pullRequest: PullRequestBadge(number: 98, state: .closed))
    case "/dev/sample-app-integration": WorktreeRowStatus(changes: LineChanges(added: 959, removed: 59))
    default: WorktreeRowStatus()
    }
  }

  private var after: some View {
    VStack(alignment: .leading, spacing: 9) {
      Text("PINNED").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
      LocalSidebarLabel(title: "sample-app", kind: .repository)
      ForEach(WorktreeGrouping.groups(trees)) { group in
        if let prefix = group.prefix {
          Label(prefix, systemImage: "chevron.down").font(.callout).foregroundStyle(.secondary)
        }
        ForEach(group.rows) { row in
          WorktreeRowView(row: row, status: status(row.path), selected: false) {}
            .padding(.leading, group.prefix == nil ? 0 : 14)
            .padding(.vertical, 3)
            .background(SidebarSelection(visible: row.isDefault).padding(.horizontal, -12))
        }
      }
    }
  }

  private var before: some View {
    VStack(alignment: .leading, spacing: 12) {
      // The previous repository heading: body text in the primary color.
      Text(verbatim: "sample-app")
      ForEach(trees, id: \.path) { tree in
        LocalSidebarButton(title: tree.branch ?? "", kind: .worktree, selected: tree.isMain) {}
          .padding(.leading, 18)
      }
    }
  }

  /// One repository's rows with the badges from a saved `gh pr list --state all --json ...` answer, to check
  /// the sidebar against real output (TAM-157). Needs `TAMOK_SNAPSHOT_GH_LIST` and `TAMOK_SNAPSHOT_REPO`.
  @Test(.enabled(if: output != nil && ProcessInfo.processInfo.environment["TAMOK_SNAPSHOT_GH_LIST"] != nil))
  func renderSidebarFromGhOutput() async throws {
    let environment = ProcessInfo.processInfo.environment
    let listing = try Data(contentsOf: URL(filePath: #require(environment["TAMOK_SNAPSHOT_GH_LIST"])))
    let repository = try #require(environment["TAMOK_SNAPSHOT_REPO"])
    let badges = try #require(PullRequestList.parse(listing))
    let porcelain = try #require(LocalCommand.read(
      "/usr/bin/git", ["-C", repository, "worktree", "list", "--porcelain", "-z"]
    ))
    let trees = LocalRepositories.worktrees(porcelain, selection: "")
    let rows = VStack(alignment: .leading, spacing: 9) {
      LocalSidebarLabel(title: URL(filePath: repository).lastPathComponent, kind: .repository)
      ForEach(WorktreeGrouping.groups(trees)) { group in
        if let prefix = group.prefix {
          Label(prefix, systemImage: "chevron.down").font(.callout).foregroundStyle(.secondary)
        }
        ForEach(group.rows) { row in
          let badge = row.branch.flatMap { WorktreePullRequests.defaultBranches.contains($0) ? nil : badges[$0] }
          WorktreeRowView(row: row, status: WorktreeRowStatus(pullRequest: badge), selected: false) {}
            .padding(.leading, group.prefix == nil ? 0 : 14)
        }
      }
    }
    let shown = trees.compactMap { $0.branch.flatMap { badges[$0] } }
    print("gh rows \(trees.count), with PR \(shown.count): " + Dictionary(grouping: shown, by: \.state)
      .map { "\($0.key.rawValue) \($0.value.count)" }.sorted().joined(separator: ", "))
    try await withWorkspaceSymbolCatalog { bundle in
      try render(rows.environment(\.worktreeSymbolBundle, bundle), name: "sidebar-gh-output")
    }
  }

  private func render(_ content: some View, name: String, width: CGFloat = 320) throws {
    let directory = try URL(filePath: #require(Self.output), directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let framed = content
      .frame(width: width, alignment: .leading)
      .padding(14)
      .background(Color(red: 0.10, green: 0.11, blue: 0.12))
      .environment(\.colorScheme, .dark)
    let renderer = ImageRenderer(content: framed)
    renderer.scale = 2
    let image = try #require(renderer.cgImage)
    let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    try png.write(to: directory.appending(path: name + ".png"))
    print("snapshot \(name) \(image.width)x\(image.height)")
  }

  @Test(.enabled(if: output != nil)) func renderSidebarBeforeAndAfter() async throws {
    try render(before, name: "sidebar-before", width: 290)
    try await withWorkspaceSymbolCatalog { bundle in
      try render(after.environment(\.worktreeSymbolBundle, bundle), name: "sidebar-after", width: 290)
    }
  }

  /// Idle, unseen, needs-you and working rows (TAM-197), next to the PR and line-count badges they share a row with.
  @Test(.enabled(if: output != nil)) func renderActivityRows() throws {
    let rows: [(String, WorktreeRowStatus)] = [
      ("feat/live-splits", WorktreeRowStatus(
        pullRequest: PullRequestBadge(number: 175, state: .merged, checks: .passing),
        activity: CheckoutActivity(idle: true, unseen: .activity)
      )),
      ("feat/keeper-history", WorktreeRowStatus(
        changes: LineChanges(added: 608, removed: 11), activity: CheckoutActivity(idle: true)
      )),
      ("fix/hook-stall", WorktreeRowStatus(
        changes: LineChanges(added: 96, removed: 23), activity: CheckoutActivity(idle: true, unseen: .activity)
      )),
      ("feat/chat-times", WorktreeRowStatus(
        pullRequest: PullRequestBadge(number: 236, state: .open, checks: .pending), agents: [.claude],
        activity: CheckoutActivity(unseen: .needsYou)
      )),
      ("feat/usage-strip", WorktreeRowStatus(
        pullRequest: PullRequestBadge(number: 239, state: .open, checks: .passing), agents: [.codex],
        activity: CheckoutActivity(unseen: .activity)
      )),
      ("feat/sparkle", WorktreeRowStatus(pullRequest: PullRequestBadge(number: 233, state: .open, checks: .passing))),
    ]
    let content = VStack(alignment: .leading, spacing: 9) {
      ForEach(rows, id: \.0) { branch, status in
        let row = WorktreeRow(path: "/dev/" + branch, branch: branch, isDefault: false, title: branch)
        WorktreeRowView(row: row, status: status, selected: false) {}
      }
    }
    try render(content, name: "sidebar-activity")
  }

  /// The tab strip with Reduce Transparency's solid highlight; `ImageRenderer` does not composite glass.
  @Test(.enabled(if: output != nil)) func renderTabStrip() throws {
    let directory = try URL(filePath: #require(Self.output), directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    func tab(_ title: String, _ state: SessionState?, _ number: Int, selected: Bool) -> some View {
      HStack(spacing: 6) {
        TabStatusMark(state: state)
        Text(verbatim: title).fontWeight(selected ? .semibold : .regular)
          .foregroundStyle(selected ? .primary : .secondary)
        Text(verbatim: "⌘\(number)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
      }
      .padding(.horizontal, 10).padding(.vertical, 5)
      .background { TabHighlight(selected: selected, reduceTransparency: true) }
    }
    let strip = HStack(spacing: 2) {
      tab("Review trail notes · Ridge", .working, 1, selected: true)
      tab("Security highs · Valley", .idle, 2, selected: false)
      tab("sample-app", nil, 3, selected: false)
      Spacer()
      Image(systemName: "plus").foregroundStyle(.secondary)
      Image(systemName: "rectangle.split.2x1").foregroundStyle(.secondary)
      Image(systemName: "chevron.down").foregroundStyle(.secondary)
    }
    .frame(width: 760)
    .padding(8)
    .background(WorkspaceChrome.frameColor)
    .environment(\.colorScheme, .dark)
    let renderer = ImageRenderer(content: strip)
    renderer.scale = 2
    let image = try #require(renderer.cgImage)
    let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    try png.write(to: directory.appending(path: "tab-strip-after.png"))
    print("snapshot tab-strip-after \(image.width)x\(image.height)")
  }
}
