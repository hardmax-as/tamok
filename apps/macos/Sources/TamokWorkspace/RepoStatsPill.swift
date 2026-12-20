import SwiftUI

/// Snapshot of focused repository context passed into `FocusedRepoStatsPill`'s segmented pill body.
private struct RepoStatsPillSnapshot {
  let worktreePath: String
  let repository: String
  let branch: String?
  let githubAllowed: Bool
  let repoAllowed: Bool
  let openPRs: [RepoOpenPullRequestItem]?
}

/// Top-bar Repo Stats pill (`Issues · PRs · Commits`) for the focused Git repository/worktree.
struct FocusedRepoStatsPill: View {
  let workspace: Workspace
  var store: RepoStatsStore = .shared
  var settings: ToolbarCustomizationSettings = .shared

  @State private var popoverOpen = false
  @State private var selectedTab: RepoStatsTab = .commits
  @State private var hoveredTab: RepoStatsTab?

  var body: some View {
    if settings.showRepoStats,
       let context = workspace.selectedWorktreeContext,
       let repository = context.repository
    {
      let globalOptIn = workspace.pullRequestOptIn == .on
      let repoAllowed = workspace.local?.repositorySettings.allowsGitHubLookups(for: repository) ?? true
      let githubAllowed = globalOptIn && repoAllowed
      let openPRs = githubAllowed
        ? workspace.pullRequests.badges[repository].map { RepoStatsParsers.openPullRequests(from: $0) }
        : nil

      pillBody(RepoStatsPillSnapshot(
        worktreePath: context.folder,
        repository: repository,
        branch: context.branch,
        githubAllowed: githubAllowed,
        repoAllowed: repoAllowed,
        openPRs: openPRs
      ))
    }
  }

  private func pillBody(_ snapshot: RepoStatsPillSnapshot) -> some View {
    segmentsRow(snapshot)
      .padding(.horizontal, 5)
      .frame(height: 28)
      .fixedSize()
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("workspace.topbar.repoStats")
      .popover(isPresented: $popoverOpen, arrowEdge: .bottom) {
        RepoActivityPopover(
          workspace: workspace,
          store: store,
          worktreePath: snapshot.worktreePath,
          repository: snapshot.repository,
          branch: snapshot.branch,
          repoAllowed: snapshot.repoAllowed,
          selectedTab: $selectedTab,
          dismiss: { popoverOpen = false }
        )
      }
      .task(id: snapshot.worktreePath) {
        await store.refreshCommitCount(worktreePath: snapshot.worktreePath)
      }
      .task(id: "\(snapshot.repository)-\(snapshot.githubAllowed)") {
        await store.refreshOpenIssueCount(repository: snapshot.repository, githubAllowed: snapshot.githubAllowed)
      }
  }

  private func segmentsRow(_ snapshot: RepoStatsPillSnapshot) -> some View {
    let issuesText = snapshot.githubAllowed ? (store.issueCount(for: snapshot.repository)?.formatted ?? "—") : "—"
    let prsText = snapshot.openPRs.map { RepoStatsFormatter.compactCount($0.count) } ?? "—"
    let commitsText = store.commitCount(for: snapshot.worktreePath).map(RepoStatsFormatter.compactCount) ?? "—"
    let issuesHelp = snapshot.githubAllowed ? "Open Issues (\(issuesText))" : "Open Issues (GitHub lookups are off)"
    let prsHelp = snapshot.githubAllowed
      ? "Open Pull Requests (\(prsText))"
      : "Open Pull Requests (GitHub lookups are off)"

    return HStack(spacing: 0) {
      segmentButton(
        symbol: "smallcircle.filled.circle", text: issuesText, tab: .issues,
        help: issuesHelp, identifier: "workspace.topbar.stats.issues"
      )
      pillDivider
      segmentButton(
        symbol: "arrow.triangle.pull", text: prsText, tab: .pullRequests,
        help: prsHelp, identifier: "workspace.topbar.stats.prs"
      )
      pillDivider
      segmentButton(
        symbol: "circle.and.line.horizontal", text: commitsText, tab: .commits,
        help: "Commits on \(snapshot.branch ?? "HEAD") (\(commitsText))",
        identifier: "workspace.topbar.stats.commits"
      )
    }
    .fixedSize(horizontal: true, vertical: false)
  }

  private var pillDivider: some View {
    Rectangle()
      .fill(Color.primary.opacity(0.14))
      .frame(width: 1, height: 11)
      .padding(.horizontal, 2)
      .accessibilityHidden(true)
  }

  private func segmentButton(
    symbol: String,
    text: String,
    tab: RepoStatsTab,
    help: String,
    identifier: String
  ) -> some View {
    let active = popoverOpen && selectedTab == tab
    let isHovered = hoveredTab == tab
    return Button {
      if popoverOpen, selectedTab == tab {
        popoverOpen = false
      } else {
        selectedTab = tab
        popoverOpen = true
      }
    } label: {
      HStack(spacing: 4) {
        Image(systemName: symbol)
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(active || isHovered ? .primary : .secondary)
        Text(verbatim: text)
          .font(.system(size: 11.5, weight: .medium).monospacedDigit())
          .foregroundStyle(text == "—" && !isHovered ? .secondary : .primary)
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
      }
      .fixedSize(horizontal: true, vertical: false)
      .padding(.horizontal, 7)
      .frame(minHeight: 24)
      .background(
        active
          ? WorkspaceChrome.selection.opacity(0.20)
          : (isHovered ? Color.primary.opacity(0.11) : Color.clear),
        in: Capsule()
      )
      .contentShape(Capsule())
      .animation(.easeOut(duration: 0.12), value: isHovered)
    }
    .buttonStyle(.plain)
    .onHover { hovering in
      if hovering {
        hoveredTab = tab
      } else if hoveredTab == tab {
        hoveredTab = nil
      }
    }
    .help(help)
    .accessibilityLabel(help)
    .accessibilityIdentifier(identifier)
  }
}

struct RepoPopoverStatusView: View {
  let loadingText: String?
  let symbol: String?
  let title: String?
  let message: String?

  init(loading: String) {
    loadingText = loading
    symbol = nil
    title = nil
    message = nil
  }

  init(symbol: String, title: String, message: String) {
    loadingText = nil
    self.symbol = symbol
    self.title = title
    self.message = message
  }

  var body: some View {
    VStack(spacing: 6) {
      if let loadingText {
        ProgressView().controlSize(.small)
        Text(loadingText).font(.callout).foregroundStyle(.secondary)
      } else {
        if let symbol {
          Image(systemName: symbol).font(.title3).foregroundStyle(.secondary)
        }
        if let title {
          Text(title).font(.subheadline.weight(.semibold))
        }
        if let message {
          Text(verbatim: message).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(16)
  }
}

/// Compact inline GitHub lookups opt-in prompt inside the Repo Activity Popover.
struct RepoGitHubOptInView: View {
  let workspace: Workspace
  let onEnabled: () async -> Void
  @State private var busy = false
  @State private var authState: GhCLIAuthState?

  var body: some View {
    VStack(spacing: 10) {
      if let authState, authState != .available {
        GhAuthActionView(workspace: workspace, state: authState)
      } else {
        Image(systemName: "hand.raised").font(.title3).foregroundStyle(.secondary)
        Text("GitHub Lookups Are Off").font(.subheadline.weight(.semibold))
        Text("Turn on GitHub lookups to inspect open issues and pull requests using your local GitHub CLI (gh).")
          .font(.caption)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
        Button("Turn On GitHub Lookups") { enableLookups() }
          .buttonStyle(.borderedProminent)
          .controlSize(.small)
          .disabled(busy)
          .accessibilityIdentifier("workspace.repoPopover.enableGitHubLookups")
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(16)
  }

  private func enableLookups() {
    Task {
      busy = true
      defer { busy = false }
      let state = await GhAuthChecker.check()
      await workspace.setLocalGitHubLookups(true)
      if state != .available {
        authState = state
      } else if workspace.pullRequestOptIn == .on {
        await onEnabled()
      }
    }
  }
}
