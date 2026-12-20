import SwiftUI
import TamokClient
import TamokProtocol

/// The session view's Changes tab (TAM-23): the branch and how far it is from its upstream and the default
/// branch, the pull request and its CI checks, the changed files with a tick each, and the commit box.
/// Paths, branch names and PR titles are session data, shown verbatim. "Whole PR" switches to the branch's
/// commits against its pull request's base, read-only (`WholePullRequestView`, TAM-54).
struct ChangesView: View {
  @Bindable var model: ChangesModel

  var body: some View {
    // The Working tree | Whole PR switch scrolls with the content, so a session with subagents keeps its room.
    Group {
      switch model.scope {
      case .workingTree: workingTree
      case .wholePR: WholePullRequestView(model: model)
      }
    }
    // Restarts when the scope changes, so only what shows is read.
    .task(id: model.scope) { await model.keepFresh() }
    .confirmationDialog(
      confirmationTitle,
      isPresented: Binding(get: { model.confirmation != nil }, set: {
        if !$0 {
          model.confirmation = nil
        }
      }),
      titleVisibility: .visible,
      presenting: model.confirmation
    ) { kind in
      Button(kind == .commit ? "Commit to \(branch)" : "Push to \(branch)", role: .destructive) {
        Task { await model.confirm(kind) }
      }
      .accessibilityIdentifier("confirm-default-branch")
      Button("Cancel", role: .cancel) { model.confirmation = nil }
    } message: { _ in
      Text(verbatim: "\(branch) is the default branch. Agents usually work on their own branch.")
    }
  }

  @ViewBuilder
  private var workingTree: some View {
    if let changes = model.changes {
      loaded(changes)
    } else if model.isLoading {
      VStack(spacing: 0) {
        ChangesScopePicker(model: model)
        ProgressView("Reading the worktree…")
          .font(.hanken(.callout))
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .accessibilityIdentifier("changes-loading")
      }
    } else {
      VStack(spacing: 0) {
        ChangesScopePicker(model: model)
        EmptyStateView(
          title: "No changes to show",
          symbol: "arrow.triangle.branch",
          message: model.errorMessage ?? "The host did not send this worktree's changes."
        )
        .frame(maxHeight: .infinity)
        .accessibilityIdentifier("changes-unavailable")
      }
    }
  }

  private var branch: String {
    model.changes?.branch ?? "this branch"
  }

  private var confirmationTitle: String {
    model.confirmation == .push ? "Push to \(branch)?" : "Commit to \(branch)?"
  }

  private func loaded(_ changes: WorktreeChanges) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        ChangesScopePicker(model: model, inset: false)
        BranchCard(changes: changes)
        if let pull = changes.pullRequest {
          PullRequestCard(pull: pull)
        }
        if let reason = ChangesStyle.blockReason(changes) {
          Label { Text(verbatim: reason) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
            .font(.hanken(.footnote, weight: .medium))
            .foregroundStyle(Palette.needsYou)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardBackground(radius: 12)
            .accessibilityIdentifier("changes-blocked")
        }
        ChangedFilesList(model: model, changes: changes)
      }
      .padding(16)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("changes-view")
    }
    .scrollDismissesKeyboard(.interactively)
    .safeAreaInset(edge: .bottom, spacing: 0) {
      VStack(spacing: 0) {
        // Review comments from any file's diff wait here until Add to Reply (TAM-247).
        DiffReviewDock(
          tray: model.reviewTray,
          detail: SessionDetailModel.activeDetail(sessionId: model.sessionId, store: model.store)
        )
        CommitBox(model: model, changes: changes)
      }
    }
  }
}

/// Working tree | Whole PR (TAM-54), at the top of each view's content.
struct ChangesScopePicker: View {
  @Bindable var model: ChangesModel
  /// Its own horizontal padding, for views whose content has none.
  var inset = true

  var body: some View {
    Picker("Show", selection: $model.scope) {
      ForEach(ChangesModel.Scope.allCases) { scope in
        Text(scope.rawValue).tag(scope)
      }
    }
    .pickerStyle(.segmented)
    .padding(.horizontal, inset ? 16 : 0)
    .padding(.vertical, inset ? 8 : 0)
    .accessibilityIdentifier("changes-scope")
  }
}

/// Branch, ahead/behind and the dirty count.
private struct BranchCard: View {
  let changes: WorktreeChanges

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        Image(systemName: "arrow.triangle.branch")
          .font(.system(size: 13, weight: .bold))
          .foregroundStyle(changes.isDefaultBranch ? Palette.needsYou : Palette.inkSecondary)
          .accessibilityHidden(true)
        Text(verbatim: changes.branch ?? "Detached HEAD")
          .font(.mono(.subheadline, weight: .semibold))
          .foregroundStyle(Palette.ink)
          .lineLimit(1)
          .truncationMode(.middle)
          .accessibilityIdentifier("changes-branch")
        if changes.isDefaultBranch {
          Text("default")
            .font(.hanken(.caption2, weight: .bold))
            .foregroundStyle(Palette.needsYou)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Palette.needsYou.opacity(0.13), in: .capsule)
        }
      }
      if let upstream = changes.upstream {
        comparison(upstream, id: "changes-upstream")
      } else if changes.branch != nil {
        Text("No upstream yet: Push creates one.")
          .font(.hanken(.caption))
          .foregroundStyle(Palette.inkSecondary)
          .accessibilityIdentifier("changes-upstream")
      }
      if let base = changes.defaultBranch {
        comparison(base, id: "changes-default")
      }
      Text(verbatim: ChangesStyle.dirty(changes))
        .font(.hanken(.footnote, weight: .semibold))
        .foregroundStyle(Palette.ink)
        .accessibilityIdentifier("changes-dirty")
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .glassSurface(radius: 14, edge: changes.blocksWrites ? Palette.edgeNeedsYou : nil)
  }

  private func comparison(_ value: BranchComparison, id: String) -> some View {
    Text(verbatim: ChangesStyle.comparison(value))
      .font(.mono(.caption))
      .foregroundStyle(Palette.inkSecondary)
      .lineLimit(1)
      .truncationMode(.middle)
      .accessibilityLabel(ChangesStyle.comparisonAccessibility(value))
      .accessibilityIdentifier(id)
  }
}

/// "⑂ #128 Fix login redirect loop", its state and every CI check by name.
private struct PullRequestCard: View {
  let pull: PullRequestDetail

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        PullRequestBadgeView(
          sessionId: "changes",
          badge: PullRequestBadge(number: pull.number, state: pull.state, checks: pull.checks, url: pull.url)
        )
        Text(verbatim: pull.title)
          .font(.hanken(.subheadline, weight: .semibold))
          .foregroundStyle(Palette.ink)
          .lineLimit(2)
      }
      if let base = pull.baseBranch {
        Text(verbatim: "into \(base)")
          .font(.mono(.caption))
          .foregroundStyle(Palette.inkSecondary)
      }
      ForEach(pull.checkRuns, id: \.name) { check in
        HStack(spacing: 6) {
          ChangesStyle.checkImage(check.state)
            .font(.caption.weight(.semibold))
            .accessibilityHidden(true)
          Text(verbatim: check.name)
            .font(.mono(.caption))
            .foregroundStyle(Palette.ink)
            .lineLimit(1)
          Spacer(minLength: 4)
          Text(verbatim: ChangesStyle.checkLabel(check.state))
            .font(.hanken(.caption, weight: .medium))
            .foregroundStyle(Palette.inkSecondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pr-check-\(check.name)")
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .glassSurface(radius: 14, edge: pull.checks == .failing ? Palette.edgeNeedsYou : nil)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(PullRequestBadgeView.label(
      PullRequestBadge(number: pull.number, state: pull.state, checks: pull.checks)
    ))
    .accessibilityIdentifier("changes-pr")
  }
}
