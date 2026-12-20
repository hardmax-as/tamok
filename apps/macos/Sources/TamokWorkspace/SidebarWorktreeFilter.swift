import Foundation
import TamokClient
import TamokProtocol

/// Filter modes for the sidebar folder/worktree list.
nonisolated enum SidebarWorktreeFilter: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
  case all
  case working
  case idle
  case active
  case needsYou
  case openPR
  case failingCI
  case merged

  var id: String {
    rawValue
  }

  var title: String {
    switch self {
    case .all: "All"
    case .working: "Working"
    case .idle: "Idle"
    case .active: "Active"
    case .needsYou: "Needs you"
    case .openPR: "Open PR"
    case .failingCI: "Failing CI"
    case .merged: "Merged"
    }
  }

  var systemImage: String {
    switch self {
    case .all: "line.3.horizontal.decrease.circle"
    case .working: "bolt.circle.fill"
    case .idle: "moon.zzz"
    case .active: "bolt.fill"
    case .needsYou: "exclamationmark.bubble.fill"
    case .openPR: "arrow.triangle.pull"
    case .failingCI: "xmark.circle.fill"
    case .merged: "arrow.triangle.merge"
    }
  }

  var emptyMessage: String {
    switch self {
    case .all: "No worktrees or folders in this workspace."
    case .working: "No worktrees or folders have an agent actively working right now."
    case .idle: "No active worktrees or terminals are sitting idle right now."
    case .active: "No worktrees have a running agent or live terminal right now."
    case .needsYou: "No agents are waiting for input or approval right now."
    case .openPR: "No worktrees have an open pull request."
    case .failingCI: "No worktrees have failing pull request checks."
    case .merged: "No worktrees have a merged pull request ready for cleanup."
    }
  }

  /// Filter modes excluding `.all`, ordered by operational urgency.
  static let activeModes: [Self] = [.needsYou, .working, .idle, .failingCI, .active, .openPR, .merged]
}

/// Pure, testable snapshot of one worktree or folder used to evaluate `SidebarWorktreeFilter`.
nonisolated struct SidebarWorktreeFilterInput: Equatable, Sendable {
  var hasRunningAgent: Bool
  var hasWorkingAgent = false
  var hasLiveTerminal: Bool
  var needsYou: Bool
  var pullRequest: PullRequestBadge?

  func matches(_ filter: SidebarWorktreeFilter) -> Bool {
    switch filter {
    case .all:
      true
    case .working:
      hasWorkingAgent
    case .idle:
      (hasRunningAgent || hasLiveTerminal) && !hasWorkingAgent && !needsYou
    case .active:
      hasRunningAgent || hasLiveTerminal
    case .needsYou:
      needsYou
    case .openPR:
      pullRequest?.state == .open || pullRequest?.state == .draft
    case .failingCI:
      pullRequest?.checks == .failing
    case .merged:
      pullRequest?.state == .merged
    }
  }
}

/// Per-filter match counts aggregated across all visible sidebar checkouts and folders.
nonisolated struct SidebarWorktreeFilterCounts: Equatable, Sendable {
  let counts: [SidebarWorktreeFilter: Int]

  init(inputs: [SidebarWorktreeFilterInput]) {
    var result: [SidebarWorktreeFilter: Int] = [:]
    for filter in SidebarWorktreeFilter.allCases {
      result[filter] = inputs.count { $0.matches(filter) }
    }
    counts = result
  }

  func count(for filter: SidebarWorktreeFilter) -> Int {
    counts[filter] ?? 0
  }

  var total: Int {
    count(for: .all)
  }
}

extension Workspace {
  /// True when any live agent session on this Mac in `path` is currently waiting for user input or approval.
  func checkoutNeedsYou(_ path: String) -> Bool {
    if !needsYouAgentMarks(in: path).isEmpty {
      return true
    }
    let sessions = localHosts.flatMap { host in
      CheckoutActivity.sessions(host.store.sessions.values, for: path, among: knownCheckouts)
    }
    return sessions.contains { $0.state.isNeedsYouState }
  }

  /// Evaluates filter attributes for a Git worktree entry.
  func worktreeFilterInput(for entry: WorktreeEntry, repositoryID: String) -> SidebarWorktreeFilterInput {
    let row = WorktreeRow(
      path: entry.path,
      branch: entry.branch,
      isDefault: entry.isMain,
      title: entry.branch ?? URL(fileURLWithPath: entry.path).lastPathComponent
    )
    let hasLiveTerminal = local.map { WorktreeCleanupModel.hasLiveTerminal(at: entry.path, in: $0) } ?? false
    return SidebarWorktreeFilterInput(
      hasRunningAgent: !runningAgents(in: entry.path).isEmpty,
      hasWorkingAgent: checkoutHasWorkingAgent(entry.path),
      hasLiveTerminal: hasLiveTerminal,
      needsYou: checkoutNeedsYou(entry.path),
      pullRequest: pullRequest(for: row, repository: repositoryID)
    )
  }

  /// Evaluates filter attributes for a plain (non-Git) folder.
  func folderFilterInput(for path: String) -> SidebarWorktreeFilterInput {
    let hasLiveTerminal = local.map { WorktreeCleanupModel.hasLiveTerminal(at: path, in: $0) } ?? false
    return SidebarWorktreeFilterInput(
      hasRunningAgent: !runningAgents(in: path).isEmpty,
      hasWorkingAgent: checkoutHasWorkingAgent(path),
      hasLiveTerminal: hasLiveTerminal,
      needsYou: checkoutNeedsYou(path),
      pullRequest: nil
    )
  }

  /// Worktrees within `repo` matching `filter`. Returns `trees` unchanged when `filter == .all`.
  func filteredWorktrees(
    in repo: RepoEntry,
    matching filter: SidebarWorktreeFilter
  ) -> [WorktreeEntry] {
    let trees = repo.worktrees ?? []
    guard filter != .all else { return trees }
    return trees.filter { worktreeFilterInput(for: $0, repositoryID: repo.id).matches(filter) }
  }

  /// True when `placePath` (Git repository or plain folder) has at least one item matching `filter`.
  func placeMatchesFilter(_ placePath: String, in local: LocalWorkspace, filter: SidebarWorktreeFilter) -> Bool {
    guard filter != .all else { return true }
    if let repo = local.repos.first(where: { $0.id == placePath }), repo.kind == .git {
      let trees = repo.worktrees ?? []
      if trees.isEmpty {
        return folderFilterInput(for: repo.id).matches(filter)
      }
      return trees.contains { worktreeFilterInput(for: $0, repositoryID: repo.id).matches(filter) }
    }
    return folderFilterInput(for: placePath).matches(filter)
  }

  /// Lightweight count of checkouts/folders with a live terminal or running agent, avoiding PR and session scans.
  func activeCheckoutCount(in local: LocalWorkspace) -> Int {
    let arranged = arrangedPlaces
    let allPlaces = arranged.pinned + arranged.others
    var total = 0
    for path in allPlaces {
      if let repo = local.repos.first(where: { $0.id == path }), repo.kind == .git {
        let trees = repo.worktrees ?? []
        if trees.isEmpty {
          if WorktreeCleanupModel.hasLiveTerminal(at: repo.id, in: local) || !runningAgents(in: repo.id).isEmpty {
            total += 1
          }
        } else {
          for tree in trees {
            if WorktreeCleanupModel.hasLiveTerminal(at: tree.path, in: local) || !runningAgents(in: tree.path).isEmpty {
              total += 1
            }
          }
        }
      } else if WorktreeCleanupModel.hasLiveTerminal(at: path, in: local) || !runningAgents(in: path).isEmpty {
        total += 1
      }
    }
    return total
  }

  /// Aggregated filter counts across every visible place/worktree on This Mac.
  func sidebarFilterCounts(in local: LocalWorkspace) -> SidebarWorktreeFilterCounts {
    let arranged = arrangedPlaces
    let allPlaces = arranged.pinned + arranged.others
    var inputs: [SidebarWorktreeFilterInput] = []
    for path in allPlaces {
      if let repo = local.repos.first(where: { $0.id == path }), repo.kind == .git {
        let trees = repo.worktrees ?? []
        if trees.isEmpty {
          inputs.append(folderFilterInput(for: repo.id))
        } else {
          for tree in trees {
            inputs.append(worktreeFilterInput(for: tree, repositoryID: repo.id))
          }
        }
      } else {
        inputs.append(folderFilterInput(for: path))
      }
    }
    return SidebarWorktreeFilterCounts(inputs: inputs)
  }
}
