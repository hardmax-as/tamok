import AppKit
import SwiftUI
import TamokClient
import TamokProtocol

/// Compact popover opened by clicking any segment of `FocusedRepoStatsPill`.
struct RepoActivityPopover: View {
  let workspace: Workspace
  let store: RepoStatsStore
  let worktreePath: String
  let repository: String
  let branch: String?
  let repoAllowed: Bool
  @Binding var selectedTab: RepoStatsTab
  let dismiss: () -> Void

  private var githubAllowed: Bool {
    workspace.pullRequestOptIn == .on && repoAllowed
  }

  private var repoName: String {
    workspace.local?.repositoryPreferences.displayTitle(
      for: repository,
      fallback: URL(fileURLWithPath: repository).lastPathComponent
    ) ?? URL(fileURLWithPath: repository).lastPathComponent
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      Divider()
      tabContent
    }
    .frame(width: 360, height: 340)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("workspace.topbar.repoActivityPopover")
    .task(id: "\(selectedTab.rawValue)-\(worktreePath)-\(repository)-\(githubAllowed)") {
      await loadActiveTab(force: false)
    }
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        VStack(alignment: .leading, spacing: 1) {
          Text(verbatim: repoName).font(.subheadline.weight(.semibold)).lineLimit(1)
          if let branch, !branch.isEmpty {
            Text(verbatim: branch).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1)
          }
        }
        Spacer()
        if workspace.pullRequestOptIn == .on {
          AnchoredMenuButton(
            title: "GitHub Lookup Options",
            entries: {
              [
                .action(title: "Turn Off GitHub Lookups", systemImage: "hand.raised") {
                  Task { await workspace.setLocalGitHubLookups(false) }
                },
              ]
            },
            label: {
              Image(systemName: "ellipsis.circle")
                .font(.caption)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
            }
          )
          .fixedSize()
          .help("GitHub Lookup Options")
          .accessibilityLabel("GitHub Lookup Options")
          .accessibilityIdentifier("workspace.repoPopover.githubOptions")
        }
        Button {
          Task { await loadActiveTab(force: true) }
        } label: {
          Image(systemName: "arrow.clockwise").font(.caption)
        }
        .buttonStyle(.borderless)
        .help("Refresh \(selectedTab.title)")
        .accessibilityLabel("Refresh \(selectedTab.title)")
        .accessibilityIdentifier("workspace.repoPopover.refresh")
      }
      Picker("Activity", selection: $selectedTab) {
        ForEach(RepoStatsTab.allCases) { tab in
          Text(tab.title).tag(tab)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .accessibilityIdentifier("workspace.repoPopover.tabs")
    }
    .padding(12)
  }

  @ViewBuilder
  private var tabContent: some View {
    switch selectedTab {
    case .commits:
      RepoActivityCommitsTab(state: store.commitsState(for: worktreePath))
    case .pullRequests:
      RepoActivityPullRequestsTab(
        workspace: workspace,
        repository: repository,
        repoName: repoName,
        repoAllowed: repoAllowed,
        onEnabled: { await store.refreshOpenIssueCount(repository: repository, githubAllowed: true, force: true) },
        openInspector: {
          dismiss()
          workspace.inspector.show(.pullRequest)
        }
      )
    case .issues:
      RepoActivityIssuesTab(
        workspace: workspace,
        store: store,
        repository: repository,
        repoName: repoName,
        repoAllowed: repoAllowed
      )
    }
  }

  private func loadActiveTab(force: Bool) async {
    switch selectedTab {
    case .commits:
      await store.loadRecentCommits(worktreePath: worktreePath, force: force)
    case .pullRequests:
      if force, githubAllowed {
        await workspace.refreshPullRequests(repositories: [repository], activation: true)
      }
    case .issues:
      await store.loadOpenIssues(repository: repository, githubAllowed: githubAllowed, force: force)
    }
  }
}

private struct RepoActivityCommitsTab: View {
  let state: RepoStatsStore.CommitsLoadState
  @State private var copiedHash: String?

  var body: some View {
    switch state {
    case .idle, .loading:
      RepoPopoverStatusView(loading: "Loading recent commits…")
    case .failed:
      RepoPopoverStatusView(
        symbol: "exclamationmark.triangle", title: "Could Not Read Commits", message: "No HEAD commit found."
      )
    case let .loaded(commits):
      if commits.isEmpty {
        RepoPopoverStatusView(
          symbol: "circle.and.line.horizontal", title: "No Commits", message: "This worktree has no commits."
        )
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 6) {
            ForEach(commits) { commit in
              commitRow(commit)
            }
          }
          .padding(10)
        }
      }
    }
  }

  private func commitRow(_ commit: RepoCommitItem) -> some View {
    Button {
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(commit.shortHash, forType: .string)
      copiedHash = commit.id
    } label: {
      HStack(alignment: .top, spacing: 8) {
        Text(verbatim: copiedHash == commit.id ? "Copied" : commit.shortHash)
          .font(.caption2.monospaced())
          .foregroundStyle(copiedHash == commit.id ? Color.green : .secondary)
          .lineLimit(1)
          .fixedSize(horizontal: true, vertical: false)
          .frame(minWidth: 66, alignment: .leading)
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: commit.subject).font(.callout).foregroundStyle(.primary).lineLimit(2)
          Text(verbatim: [commit.author, commit.relativeDate].filter { !$0.isEmpty }.joined(separator: " · "))
            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 6)
      .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help("Click to copy \(commit.shortHash)")
  }
}

private struct RepoActivityPullRequestsTab: View {
  let workspace: Workspace
  let repository: String
  let repoName: String
  let repoAllowed: Bool
  let onEnabled: () async -> Void
  let openInspector: () -> Void

  @Environment(\.worktreeSymbolBundle) private var bundle

  var body: some View {
    if !repoAllowed {
      RepoPopoverStatusView(
        symbol: "hand.raised",
        title: "GitHub Lookups Disabled for Repository",
        message: "Enable GitHub lookups in Repository Settings to view pull requests for \(repoName)."
      )
    } else if workspace.pullRequestOptIn != .on {
      RepoGitHubOptInView(workspace: workspace, onEnabled: onEnabled)
    } else {
      let prs = RepoStatsParsers.openPullRequests(from: workspace.pullRequests.badges[repository])
      VStack(spacing: 0) {
        if prs.isEmpty {
          RepoPopoverStatusView(
            symbol: "arrow.triangle.pull",
            title: "No Open Pull Requests",
            message: "No open or draft pull requests cached for \(repoName)."
          )
        } else {
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
              ForEach(prs) { item in pullRequestRow(item) }
            }
            .padding(10)
          }
        }
        Divider()
        HStack {
          Spacer()
          Button("Open PR Inspector", systemImage: "sidebar.right", action: openInspector)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier("workspace.repoPopover.openPRInspector")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
      }
    }
  }

  private func pullRequestRow(_ item: RepoOpenPullRequestItem) -> some View {
    Button {
      if let url = item.url {
        NSWorkspace.shared.open(url)
      }
    } label: {
      HStack(alignment: .top, spacing: 8) {
        PullRequestIcon(state: item.badge.state, bundle: bundle).font(.callout).frame(width: 16, height: 16)
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 4) {
            Text(verbatim: "#\(item.number)").font(.caption.weight(.semibold).monospacedDigit())
              .foregroundStyle(.secondary)
            Text(verbatim: item.badge.title ?? "Pull Request #\(item.number)").font(.callout)
              .foregroundStyle(.primary).lineLimit(1)
          }
          HStack(spacing: 6) {
            Text(verbatim: item.branch).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1)
            if let checks = item.badge.checks {
              ElvCheckMark(checks, bundle: bundle).font(.caption2)
            }
          }
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 6)
      .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(item.url == nil)
    .help(item.url != nil ? "Open #\(item.number) in browser" : "No pull request URL")
  }
}

private struct RepoActivityIssuesTab: View {
  let workspace: Workspace
  let store: RepoStatsStore
  let repository: String
  let repoName: String
  let repoAllowed: Bool
  @State private var authState: GhCLIAuthState?

  var body: some View {
    if !repoAllowed {
      RepoPopoverStatusView(
        symbol: "hand.raised",
        title: "GitHub Lookups Disabled for Repository",
        message: "Enable GitHub lookups in Repository Settings to view issues for \(repoName)."
      )
    } else if workspace.pullRequestOptIn != .on {
      RepoGitHubOptInView(workspace: workspace, onEnabled: {
        await store.loadOpenIssues(repository: repository, githubAllowed: true, force: true)
      })
    } else if !store.canLookUpIssues {
      GhAuthActionView(workspace: workspace, state: .notInstalled)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      issuesStateContent
    }
  }

  @ViewBuilder
  private var issuesStateContent: some View {
    switch store.issuesState(for: repository) {
    case .idle, .loading:
      RepoPopoverStatusView(loading: "Loading open issues…")
    case .failed:
      Group {
        if let authState, authState != .available {
          GhAuthActionView(workspace: workspace, state: authState)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          RepoPopoverStatusView(
            symbol: "exclamationmark.triangle",
            title: "Could Not Load Issues",
            message: "Verify gh is signed in and this repository has a GitHub remote."
          )
        }
      }
      .task(id: repository) {
        authState = await GhAuthChecker.check()
      }
    case let .loaded(issues):
      if issues.isEmpty {
        RepoPopoverStatusView(
          symbol: "checkmark.circle", title: "No Open Issues", message: "No open issues found for \(repoName)."
        )
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 6) {
            ForEach(issues) { issue in issueRow(issue) }
          }
          .padding(10)
        }
      }
    }
  }

  private func issueRow(_ issue: RepoIssueItem) -> some View {
    Button {
      if let url = issue.url {
        NSWorkspace.shared.open(url)
      }
    } label: {
      VStack(alignment: .leading, spacing: 4) {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
          Text(verbatim: "#\(issue.number)").font(.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(.secondary)
          Text(verbatim: issue.title).font(.callout).foregroundStyle(.primary).lineLimit(2)
          Spacer(minLength: 0)
        }
        if !issue.labels.isEmpty {
          HStack(spacing: 4) {
            ForEach(issue.labels) { label in
              Text(verbatim: label.name)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Color.primary.opacity(0.08), in: Capsule())
            }
          }
        }
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 6)
      .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(issue.url == nil)
    .help(issue.url != nil ? "Open issue #\(issue.number) in browser" : "No issue URL")
  }
}
