import AppKit
import SwiftUI

/// Merge, Ready for Review, Close and CI log/rerun buttons for the Pull Request Inspector.
/// Every button is an explicit click; Merge and Close ask for confirmation first, and failed logs are
/// only pasted into a terminal (never submitted) when the user clicks "Send Failed Logs to Agent".
struct PullRequestActionsCard: View {
  let detail: PullRequestDetail
  let repository: String
  let settings: ResolvedRepositorySettings
  let actions: PullRequestActionStore
  let insertIntoTerminal: (String) -> Bool
  let reload: () async -> Void

  @State private var confirming: Confirmation?

  enum Confirmation: String, Identifiable {
    case merge
    case close

    var id: String {
      rawValue
    }
  }

  private var isOpenOrDraft: Bool {
    detail.state == .open || detail.state == .draft
  }

  var body: some View {
    if isOpenOrDraft || !detail.failedRunIDs.isEmpty {
      VStack(alignment: .leading, spacing: 8) {
        Text("Actions").font(.subheadline.weight(.semibold))
        if !actions.canRun {
          Text("Install the GitHub CLI (gh) to act on this pull request.")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        if isOpenOrDraft {
          pullRequestButtons
        }
        if !detail.failedRunIDs.isEmpty {
          Divider()
          ciButtons
        }
        feedbackRow
      }
      .modifier(InspectorCardChrome())
      .disabled(!actions.canRun)
      .alert(item: $confirming) { confirmation in
        alert(for: confirmation)
      }
    }
  }

  @ViewBuilder
  private var pullRequestButtons: some View {
    if detail.state == .open {
      actionButton(
        settings.mergeStrategy.buttonTitle, systemImage: "arrow.triangle.merge", kind: .merge,
        prominent: true, identifier: "inspector.pr.merge"
      ) { confirming = .merge }
    }
    if detail.state == .draft {
      actionButton(
        "Mark Ready for Review", systemImage: "eye", kind: .markReady, identifier: "inspector.pr.ready"
      ) {
        Task {
          if await actions.markReady(detail, repository: repository) {
            await reload()
          }
        }
      }
    }
    actionButton(
      "Close Pull Request…", systemImage: "xmark.circle", kind: .close, identifier: "inspector.pr.close"
    ) { confirming = .close }
  }

  private var ciButtons: some View {
    VStack(alignment: .leading, spacing: 6) {
      let count = detail.failedRunIDs.count
      Text(verbatim: "\(count) failed workflow run\(count == 1 ? "" : "s")")
        .font(.caption)
        .foregroundStyle(.secondary)
      actionButton(
        "Copy Failed CI Logs", systemImage: "doc.on.clipboard", kind: .logs, identifier: "inspector.pr.copyLogs"
      ) {
        Task {
          guard let text = await actions.fetchFailedLogs(detail, repository: repository) else { return }
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(text, forType: .string)
          actions.noteCopiedLogs(characters: text.count)
        }
      }
      actionButton(
        "Send Failed Logs to Agent", systemImage: "text.insert", kind: .logs, identifier: "inspector.pr.sendLogs"
      ) {
        Task { await sendLogsToAgent() }
      }
      .help("Pastes the failed log into the focused terminal without pressing Return.")
      actionButton(
        "Re-run Failed Jobs", systemImage: "arrow.clockwise.circle", kind: .rerun, identifier: "inspector.pr.rerun"
      ) {
        Task {
          if await actions.rerunFailedJobs(detail, repository: repository) {
            await reload()
          }
        }
      }
    }
  }

  @ViewBuilder
  private var feedbackRow: some View {
    if let feedback = actions.feedback {
      HStack(alignment: .top, spacing: 6) {
        switch feedback {
        case let .success(text):
          Image(systemName: "checkmark.circle").foregroundStyle(.green)
          Text(verbatim: text).foregroundStyle(.secondary)
        case let .failure(text):
          Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
          Text(verbatim: text).foregroundStyle(.secondary)
        }
        Spacer(minLength: 4)
        Button {
          actions.dismissFeedback()
        } label: {
          Image(systemName: "xmark").font(.caption2)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Dismiss")
      }
      .font(.caption)
      .fixedSize(horizontal: false, vertical: true)
      .accessibilityIdentifier("inspector.pr.actionFeedback")
    }
  }

  private func actionButton(
    _ title: String,
    systemImage: String,
    kind: PullRequestActionStore.Kind,
    prominent: Bool = false,
    identifier: String,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      HStack(spacing: 6) {
        if actions.running == kind {
          ProgressView().controlSize(.mini)
        } else {
          Image(systemName: systemImage)
        }
        Text(verbatim: title)
      }
      .frame(maxWidth: .infinity)
    }
    .buttonStyle(ActionButtonStyle(prominent: prominent))
    .controlSize(.small)
    .disabled(actions.running != nil)
    .accessibilityIdentifier(identifier)
  }

  private func alert(for confirmation: Confirmation) -> Alert {
    switch confirmation {
    case .merge:
      Alert(
        title: Text(verbatim: "Merge Pull Request #\(detail.number)?"),
        message: Text(verbatim: PullRequestActionsCard.mergeMessage(detail: detail, settings: settings)),
        primaryButton: .default(Text(verbatim: settings.mergeStrategy.confirmationVerb)) {
          Task { await merge() }
        },
        secondaryButton: .cancel()
      )
    case .close:
      Alert(
        title: Text(verbatim: "Close Pull Request #\(detail.number)?"),
        message: Text(verbatim: "The pull request is closed without merging. The branch and worktree are kept."),
        primaryButton: .destructive(Text("Close Pull Request")) {
          Task {
            if await actions.close(detail, repository: repository) {
              await reload()
            }
          }
        },
        secondaryButton: .cancel()
      )
    }
  }

  /// Confirmation copy naming the strategy, target branch, head commit, checks and post-merge behaviour.
  static func mergeMessage(detail: PullRequestDetail, settings: ResolvedRepositorySettings) -> String {
    let target = detail.baseRefName.isEmpty ? "the base branch" : detail.baseRefName
    var lines = [
      "Strategy: \(settings.mergeStrategy.label) (from repository settings)",
      "Into: \(target) ← \(detail.headRefName)",
    ]
    if let sha = detail.headRefOid {
      lines.append("Head commit: \(sha.prefix(7)) (refused if the branch moved)")
    }
    let summary = detail.checkSummary
    if summary.failed > 0 || summary.pending > 0 {
      lines.append("Checks: \(summary.description)")
    }
    lines.append("After merge: \(settings.postMergeAction.label). The branch is not deleted.")
    return lines.joined(separator: "\n")
  }

  private func merge() async {
    guard await actions.merge(detail, repository: repository, strategy: settings.mergeStrategy) else { return }
    if settings.postMergeAction == .markForCleanup {
      let message = "Merged PR #\(detail.number). This worktree is listed under the Merged filter for cleanup."
      actions.note(.success(message))
    }
    await reload()
  }

  private func sendLogsToAgent() async {
    guard let text = await actions.fetchFailedLogs(detail, repository: repository) else { return }
    let prompt = FailedLogFormatter.agentPrompt(pullRequest: detail.number, log: text)
    if insertIntoTerminal(prompt) {
      actions.note(.success("Inserted failed logs into the active terminal (not submitted)."))
    } else {
      actions.note(.failure("Focus a local agent terminal first."))
    }
  }
}

private struct ActionButtonStyle: PrimitiveButtonStyle {
  let prominent: Bool

  func makeBody(configuration: Configuration) -> some View {
    if prominent {
      Button(configuration).buttonStyle(.borderedProminent)
    } else {
      Button(configuration).buttonStyle(.bordered)
    }
  }
}
