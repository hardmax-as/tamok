import AppKit
import SwiftUI
import TamokClient
import TamokProtocol

/// Right-side Pull Request Inspector panel (TAM-240): respects `PullRequestOptIn`, shows PR summary,
/// branch refs, author/commits/diff stats, and individual CI checks with summary ring.
struct PullRequestInspectorView: View {
  let workspace: Workspace
  let close: () -> Void
  @Environment(\.worktreeSymbolBundle) private var bundle
  @State private var commentTarget: InspectorCommentTarget?
  @State private var authState: GhCLIAuthState?
  @State private var actions = PullRequestActionStore()

  private var store: PullRequestDetailStore {
    workspace.inspector.pullRequestDetails
  }

  private var reviewTray: InspectorDiffCommentTray {
    workspace.inspector.reviewTray
  }

  var body: some View {
    let context = workspace.selectedWorktreeContext
    let optIn = workspace.pullRequestOptIn
    VStack(alignment: .leading, spacing: 0) {
      header(context: context, optIn: optIn)
      Divider()
      content(context: context, optIn: optIn)
      InspectorReviewTrayView(workspace: workspace, tray: reviewTray)
    }
    .task(id: "\(optIn)-\(context?.repository ?? "")-\(context?.branch ?? "")") {
      actions.dismissFeedback()
      guard optIn == .on else {
        store.clear()
        return
      }
      if let repo = context?.repository, let branch = context?.branch {
        await store.load(repository: repo, branch: branch, optIn: optIn)
      }
    }
    .sheet(item: $commentTarget) { target in
      InspectorCommentComposerSheet(
        target: target,
        onStage: { comment in
          reviewTray.add(comment)
          commentTarget = nil
        },
        onCancel: { commentTarget = nil }
      )
    }
  }

  private func header(context: SelectedWorktreeContext?, optIn: PullRequestOptIn) -> some View {
    HStack(spacing: 8) {
      Label("Pull Request", systemImage: "arrow.triangle.pull")
        .font(.headline)
      Spacer()
      if optIn == .on, let repo = context?.repository, let branch = context?.branch,
         !WorktreePullRequests.defaultBranches.contains(branch)
      {
        Button {
          Task { await store.load(repository: repo, branch: branch, optIn: optIn, force: true) }
        } label: {
          Image(systemName: "arrow.clockwise")
        }
        .buttonStyle(.borderless)
        .help("Refresh Pull Request")
        .accessibilityLabel("Refresh Pull Request")
        .accessibilityIdentifier("inspector.pr.refresh")
      }
      Button(action: close) {
        Image(systemName: "xmark")
      }
      .buttonStyle(.borderless)
      .help("Hide Inspector")
      .accessibilityLabel("Hide Inspector")
      .accessibilityIdentifier("inspector.close")
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
  }

  @ViewBuilder
  private func content(context: SelectedWorktreeContext?, optIn: PullRequestOptIn) -> some View {
    if optIn != .on {
      PullRequestOptInPrompt(workspace: workspace, context: context, canLookUp: store.canLookUp)
    } else if !store.canLookUp {
      GhAuthActionView(workspace: workspace, state: .notInstalled)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if let repo = context?.repository, let branch = context?.branch {
      if WorktreePullRequests.defaultBranches.contains(branch) {
        emptyState(
          symbol: "arrow.triangle.branch",
          title: "Default Branch",
          message: "Select a feature worktree branch to inspect its pull request."
        )
      } else {
        branchStateView(repository: repo, branch: branch, state: store.state(repository: repo, branch: branch))
      }
    } else {
      emptyState(
        symbol: "arrow.triangle.branch",
        title: "No Git Branch Selected",
        message: "Select a local Git worktree in the sidebar to inspect its pull request."
      )
    }
  }

  @ViewBuilder
  private func branchStateView(
    repository: String,
    branch: String,
    state: PullRequestDetailStore.LoadState
  ) -> some View {
    switch state {
    case .idle, .loading:
      VStack(spacing: 10) {
        ProgressView().controlSize(.small)
        Text("Loading pull request…").font(.callout).foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    case .noPullRequest:
      emptyState(
        symbol: "arrow.triangle.pull",
        title: "No Pull Request",
        message: "No pull request found for branch \(branch)."
      )
    case .failed:
      VStack(spacing: 10) {
        if let authState, authState != .available {
          GhAuthActionView(workspace: workspace, state: authState)
        } else {
          emptyState(
            symbol: "exclamationmark.triangle",
            title: "Could Not Load Pull Request",
            message: "Check that gh is signed in and can reach this repository."
          )
        }
        Button("Try Again") {
          Task {
            authState = await GhAuthChecker.check()
            await store.load(repository: repository, branch: branch, optIn: workspace.pullRequestOptIn, force: true)
          }
        }
        .buttonStyle(.bordered)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .padding(.bottom, 16)
      .task(id: "\(repository)-\(branch)") {
        authState = await GhAuthChecker.check()
      }
    case let .loaded(detail):
      loadedView(detail, repository: repository, branch: branch)
    }
  }

  private func loadedView(_ detail: PullRequestDetail, repository: String, branch: String) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        PullRequestDetailCards(detail: detail, bundle: bundle) {
          commentTarget = InspectorCommentTarget(path: "PR #\(detail.number)", line: nil, snippet: detail.title)
        }
        PullRequestActionsCard(
          detail: detail,
          repository: repository,
          settings: workspace.local?.repositorySettings.resolved(for: repository) ?? .default,
          actions: actions,
          insertIntoTerminal: { workspace.insertTextIntoActiveTerminal($0) },
          reload: {
            await store.load(repository: repository, branch: branch, optIn: workspace.pullRequestOptIn, force: true)
          }
        )
      }
      .padding(14)
    }
    .textSelection(.enabled)
  }

  private func emptyState(symbol: String, title: String, message: String) -> some View {
    VStack(spacing: 8) {
      Image(systemName: symbol).font(.title2).foregroundStyle(.secondary)
      Text(title).font(.subheadline.weight(.semibold))
      Text(verbatim: message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(20)
  }
}

private struct PullRequestDetailCards: View {
  let detail: PullRequestDetail
  let bundle: Bundle
  let onAddComment: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      summaryCard
      metadataCard
      checksCard
    }
  }

  private var summaryCard: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 6) {
        PullRequestIcon(state: detail.state, bundle: bundle).font(.callout)
        Text(verbatim: "#\(detail.number)").font(.callout.weight(.semibold).monospacedDigit())
        stateBadge(detail.state)
        Spacer()
      }
      Text(verbatim: detail.title).font(.headline).fixedSize(horizontal: false, vertical: true)
      if !detail.baseRefName.isEmpty || !detail.headRefName.isEmpty {
        HStack(spacing: 4) {
          Text(verbatim: detail.baseRefName)
          Image(systemName: "arrow.left").font(.caption2).foregroundStyle(.secondary)
          Text(verbatim: detail.headRefName)
        }
        .font(.caption.monospaced())
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.middle)
      }
      if let url = detail.url {
        Button {
          NSWorkspace.shared.open(url)
        } label: {
          Label("Open in Browser", systemImage: "arrow.up.right").frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .pointerStyle(.link)
        .accessibilityIdentifier("inspector.pr.openBrowser")
      }
      Button(action: onAddComment) {
        Label("Add Review Comment", systemImage: "text.bubble").frame(maxWidth: .infinity)
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .accessibilityIdentifier("inspector.pr.addComment")
    }
    .modifier(InspectorCardChrome())
  }

  private var metadataCard: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let author = detail.author {
        metadataRow("Author") { Text(verbatim: "@\(author)").font(.callout) }
      }
      metadataRow("Commits") { Text(verbatim: "\(detail.commitCount)").font(.callout.monospacedDigit()) }
      metadataRow("Changes") {
        HStack(spacing: 6) {
          Text(verbatim: "+\(detail.additions)").foregroundStyle(.green)
          Text(verbatim: "-\(detail.deletions)").foregroundStyle(.red)
        }
        .font(.callout.monospacedDigit())
      }
    }
    .modifier(InspectorCardChrome())
  }

  private var checksCard: some View {
    let summary = detail.checkSummary
    return VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        CheckSummaryRing(summary: summary, bundle: bundle)
        VStack(alignment: .leading, spacing: 2) {
          Text("Checks").font(.subheadline.weight(.semibold))
          Text(verbatim: summary.description).font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
      }
      if !detail.checks.isEmpty {
        Divider()
        LazyVStack(alignment: .leading, spacing: 6) {
          ForEach(detail.checks) { check in
            checkRow(check)
          }
        }
      }
    }
    .modifier(InspectorCardChrome())
  }

  private func metadataRow(_ label: String, @ViewBuilder value: () -> some View) -> some View {
    HStack {
      Text(label).font(.callout).foregroundStyle(.secondary)
      Spacer()
      value()
    }
  }

  @ViewBuilder
  private func checkRow(_ check: PullRequestCheckItem) -> some View {
    let row = HStack(spacing: 8) {
      checkIcon(check.outcome).frame(width: 14, height: 14)
      VStack(alignment: .leading, spacing: 1) {
        Text(verbatim: check.name).font(.callout).lineLimit(1).truncationMode(.tail)
        if let detail = check.detail {
          Text(verbatim: detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
      }
      Spacer(minLength: 4)
      Text(verbatim: check.outcome.label).font(.caption).foregroundStyle(.secondary)
      if check.url != nil {
        Image(systemName: "arrow.up.right").font(.caption2).foregroundStyle(.tertiary)
      }
    }
    .padding(.vertical, 3)
    .contentShape(Rectangle())

    if let url = check.url {
      Button {
        NSWorkspace.shared.open(url)
      } label: {
        row
      }
      .buttonStyle(.plain)
      .pointerStyle(.link)
    } else {
      row
    }
  }

  @ViewBuilder
  private func checkIcon(_ outcome: PullRequestCheckItem.Outcome) -> some View {
    if let badge = outcome.badgeCheck {
      ElvCheckMark(badge, bundle: bundle).font(.caption)
    } else {
      Image(systemName: outcome == .skipped ? "slash.circle" : "minus.circle")
        .font(.caption)
        .foregroundStyle(.secondary)
    }
  }

  private func stateBadge(_ state: PullRequestBadge.State) -> some View {
    let (label, color): (String, Color) = switch state {
    case .open: ("Open", Color("StatusWorking", bundle: bundle))
    case .draft: ("Draft", .secondary)
    case .merged: ("Merged", Color("StatusMerged", bundle: bundle))
    case .closed: ("Closed", .secondary)
    case .unknown: ("Pull Request", .secondary)
    }
    return Text(label)
      .font(.caption.weight(.medium))
      .foregroundStyle(color)
      .padding(.horizontal, 7)
      .padding(.vertical, 2)
      .background(color.opacity(0.16), in: Capsule())
  }
}

struct InspectorCardChrome: ViewModifier {
  func body(content: Content) -> some View {
    content
      .padding(12)
      .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(.white.opacity(0.08)))
  }
}

private struct CheckSummaryRing: View {
  let summary: PullRequestCheckSummary
  let bundle: Bundle

  private var tint: Color {
    switch summary.overall {
    case .passing: Color("StatusWorking", bundle: bundle)
    case .pending: Color("StatusChecksPending", bundle: bundle)
    case .failing: Color("StatusFailed", bundle: bundle)
    case .unknown, nil: .secondary
    }
  }

  var body: some View {
    ZStack {
      Circle().stroke(.white.opacity(0.14), lineWidth: 3)
      Circle()
        .trim(from: 0, to: summary.total > 0 ? max(0.08, summary.completionFraction) : 0)
        .stroke(tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
        .rotationEffect(.degrees(-90))
      if let overall = summary.overall {
        ElvCheckMark(overall, bundle: bundle).font(.caption2)
      } else {
        Image(systemName: "minus").font(.caption2).foregroundStyle(.secondary)
      }
    }
    .frame(width: 28, height: 28)
    .accessibilityHidden(true)
  }
}
