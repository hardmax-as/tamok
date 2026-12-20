import Foundation

public extension ServerFrame {
  /// The session sequence number, for frames that change the session list.
  var seq: UInt64? {
    switch self {
    case .localModels, .groups, .agentMarks, .sizeEpoch, .startOptions, .startResult:
      nil
    case let .snapshot(seq, _), let .sessionUpdated(seq, _), let .sessionRemoved(seq, _):
      seq
    case .transcript, .screen, .writeResult, .error, .pong, .earnings, .earningsUnsupported, .hostStatus, .pushKey,
         .pushRoute, .subagentTranscript, .agentSearch, .approvalPage, .terminalHistory, .codexConversation,
         .todayStats, .usageLimits, .changes, .fileDiff, .repos, .repoLogo, .worktreeCleanup, .settings, .hookPlan,
         .njunisInstallProgress, .branchDiff,
         .attachmentStored, .fileContent, .streamingText, .pullRequestDetails, .sessionResources,
         .transcriptUnavailable, .transcriptPage:
      nil
    }
  }
}
