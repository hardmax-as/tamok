import Foundation
import Observation
import TamokClient
import TamokProtocol

/// View model for the on-demand Worktree Storage & Cleanup sheet (`TAM-248`).
@Observable
final class WorktreeCleanupModel {
  typealias ScanStreamFactory = @Sendable ([WorktreeStorageScanner.Candidate]) -> AsyncStream<WorktreeStorageItem>

  static let measuringDeletionBlockReason = "Waiting for worktree status check to finish before deleting."

  enum SortOrder: String, CaseIterable, Identifiable {
    case largestFirst
    case byRepository

    var id: String {
      rawValue
    }

    var title: String {
      switch self {
      case .largestFirst: "Largest first"
      case .byRepository: "By repository"
      }
    }
  }

  private(set) var items: [WorktreeStorageItem] = []
  private(set) var measuringIDs: Set<String> = []
  private(set) var isScanning = false
  private(set) var deletingID: String?
  var sortOrder: SortOrder = .largestFirst
  var errorMessage: String?
  var pendingDeletion: WorktreeStorageItem?
  var confirmingDirtyDeletion: WorktreeStorageItem?
  var deleteLocalBranch = false

  @ObservationIgnored private let makeScanStream: ScanStreamFactory
  @ObservationIgnored private var scanGeneration: UInt64 = 0
  @ObservationIgnored private var activeScanTask: Task<Void, Never>?

  init(
    makeScanStream: @escaping ScanStreamFactory = { candidates in
      WorktreeStorageScanner.scanStream(candidates: candidates)
    }
  ) {
    self.makeScanStream = makeScanStream
  }

  var totalCount: Int {
    items.count
  }

  var measuredCount: Int {
    items.count { !measuringIDs.contains($0.id) }
  }

  var totalBytes: UInt64 {
    items.reduce(0) { partial, item in
      measuringIDs.contains(item.id) ? partial : partial &+ item.diskBytes
    }
  }

  var statusSummary: String {
    let noun = totalCount == 1 ? "worktree" : "worktrees"
    if isScanning {
      guard totalCount > 0 else { return "Scanning local Git worktrees…" }
      return "Scanning \(measuredCount) of \(totalCount) \(noun) · "
        + WorktreeStorageFormatter.bytes(totalBytes) + " measured so far"
    }
    return "\(totalCount) \(noun) · " + WorktreeStorageFormatter.bytes(totalBytes) + " total"
  }

  func isMeasuring(_ item: WorktreeStorageItem) -> Bool {
    measuringIDs.contains(item.id)
  }

  func deletionBlockReason(for item: WorktreeStorageItem) -> String? {
    if let reason = item.deletionBlockReason {
      return reason
    }
    if isMeasuring(item) {
      return Self.measuringDeletionBlockReason
    }
    return nil
  }

  func canDelete(_ item: WorktreeStorageItem) -> Bool {
    deletionBlockReason(for: item) == nil
  }

  var sortedItems: [WorktreeStorageItem] {
    switch sortOrder {
    case .largestFirst:
      items.sorted(by: compareMeasuringThenSize)
    case .byRepository:
      items.sorted { lhs, rhs in
        let repoOrder = lhs.repositoryName.localizedStandardCompare(rhs.repositoryName)
        if repoOrder != .orderedSame {
          return repoOrder == .orderedAscending
        }
        if lhs.isMainCheckout != rhs.isMainCheckout {
          return lhs.isMainCheckout
        }
        return compareMeasuringThenSize(lhs, rhs)
      }
    }
  }

  /// Cancels any in-flight scan and immediately populates placeholder rows before streaming measurements.
  @discardableResult
  func startScan(workspace: Workspace) -> Task<Void, Never>? {
    startScan(candidates: Self.candidates(from: workspace))
  }

  @discardableResult
  func startScan(candidates: [WorktreeStorageScanner.Candidate]) -> Task<Void, Never>? {
    cancelScan()
    scanGeneration &+= 1
    let generation = scanGeneration
    errorMessage = nil

    var seenPaths: Set<String> = []
    let uniqueCandidates = candidates.filter { seenPaths.insert($0.path).inserted }
    guard !uniqueCandidates.isEmpty else {
      items = []
      measuringIDs = []
      isScanning = false
      return nil
    }

    // Phase 1: Immediate first paint from in-memory candidates.
    items = uniqueCandidates.map(Self.placeholderItem(for:))
    measuringIDs = Set(uniqueCandidates.map(\.path))
    isScanning = true

    // Phase 2: Stream measured disk usage and Git status progressively.
    let stream = makeScanStream(uniqueCandidates)
    let task = Task { [weak self] in
      for await measured in stream {
        guard let self, !Task.isCancelled, scanGeneration == generation else {
          break
        }
        applyMeasuredItem(measured)
      }
      guard let self, scanGeneration == generation else { return }
      activeScanTask = nil
      isScanning = false
    }
    activeScanTask = task
    return task
  }

  func scan(workspace: Workspace) async {
    await scan(candidates: Self.candidates(from: workspace))
  }

  func scan(candidates: [WorktreeStorageScanner.Candidate]) async {
    guard let task = startScan(candidates: candidates) else { return }
    let generation = scanGeneration
    await withTaskCancellationHandler {
      await task.value
    } onCancel: {
      task.cancel()
    }
    if scanGeneration == generation {
      cancelScan()
    }
  }

  func cancelScan() {
    scanGeneration &+= 1
    activeScanTask?.cancel()
    activeScanTask = nil
    isScanning = false
  }

  func load(items: [WorktreeStorageItem]) {
    cancelScan()
    self.items = items
    measuringIDs = []
  }

  private func applyMeasuredItem(_ measured: WorktreeStorageItem) {
    measuringIDs.remove(measured.id)
    if let index = items.firstIndex(where: { $0.id == measured.id }) {
      items[index] = measured
    }
  }

  private func compareMeasuringThenSize(_ lhs: WorktreeStorageItem, _ rhs: WorktreeStorageItem) -> Bool {
    let lhsMeasuring = measuringIDs.contains(lhs.id)
    let rhsMeasuring = measuringIDs.contains(rhs.id)
    if lhsMeasuring != rhsMeasuring {
      return !lhsMeasuring
    }
    if !lhsMeasuring, lhs.diskBytes != rhs.diskBytes {
      return lhs.diskBytes > rhs.diskBytes
    }
    return Self.stableTieBreak(lhs, rhs)
  }
}

extension WorktreeCleanupModel {
  /// Opens explicit confirmation for deleting `item`, or surfaces the safety block reason.
  func requestDelete(_ item: WorktreeStorageItem) {
    if let reason = deletionBlockReason(for: item) {
      errorMessage = reason
      return
    }
    errorMessage = nil
    deleteLocalBranch = false
    pendingDeletion = item
  }

  func cancelDelete() {
    pendingDeletion = nil
    confirmingDirtyDeletion = nil
    deleteLocalBranch = false
  }

  /// Executes deletion after explicit confirmation, re-checking agents, terminals, and dirty status before removal.
  @discardableResult
  func confirmDelete(
    _ item: WorktreeStorageItem,
    allowDirty: Bool = false,
    deleteBranch: Bool? = nil,
    in workspace: Workspace?
  ) async -> Bool {
    let shouldDeleteBranch = deleteBranch ?? deleteLocalBranch
    pendingDeletion = nil
    confirmingDirtyDeletion = nil
    errorMessage = nil
    if let reason = liveBlockReason(for: item, in: workspace) {
      errorMessage = reason
      deleteLocalBranch = false
      return false
    }
    if !allowDirty {
      if item.isDirty {
        deleteLocalBranch = shouldDeleteBranch
        confirmingDirtyDeletion = item
        return false
      }
      let freshDirty = await WorktreeStorageScanner.checkDirtyFileCount(at: item.path)
      if freshDirty == nil || (freshDirty ?? 0) > 0 {
        deleteLocalBranch = shouldDeleteBranch
        confirmingDirtyDeletion = WorktreeStorageItem(
          id: item.id, repositoryRoot: item.repositoryRoot, repositoryName: item.repositoryName,
          path: item.path, branch: item.branch, isMainCheckout: item.isMainCheckout,
          diskBytes: item.diskBytes, lastActivity: item.lastActivity, dirtyFileCount: freshDirty,
          pullRequest: item.pullRequest, activeAgents: item.activeAgents, hasLiveTerminal: item.hasLiveTerminal
        )
        return false
      }
    }
    deletingID = item.id
    defer {
      deletingID = nil
      deleteLocalBranch = false
    }
    do {
      try await WorktreeStorageScanner.removeWorktree(item, confirmDirty: allowDirty)
      measuringIDs.remove(item.id)
      items.removeAll { $0.id == item.id }
      if shouldDeleteBranch, let branch = item.branch, WorktreeBranchCleanup.canDeleteLocalBranch(branch) {
        errorMessage = await WorktreeBranchCleanup.deleteLocalBranch(
          named: branch, in: item.repositoryRoot, force: allowDirty
        )
      }
      await workspace?.local?.refreshRepositories()
      return true
    } catch {
      errorMessage = error.localizedDescription
      return false
    }
  }

  private static func placeholderItem(for candidate: WorktreeStorageScanner.Candidate) -> WorktreeStorageItem {
    WorktreeStorageItem(
      id: candidate.path,
      repositoryRoot: candidate.repositoryRoot,
      repositoryName: candidate.repositoryName,
      path: candidate.path,
      branch: candidate.branch,
      isMainCheckout: candidate.isMainCheckout,
      diskBytes: 0,
      lastActivity: nil,
      dirtyFileCount: nil,
      pullRequest: candidate.pullRequest,
      activeAgents: candidate.activeAgents,
      hasLiveTerminal: candidate.hasLiveTerminal
    )
  }

  private static func stableTieBreak(_ lhs: WorktreeStorageItem, _ rhs: WorktreeStorageItem) -> Bool {
    let nameOrder = lhs.displayName.localizedStandardCompare(rhs.displayName)
    if nameOrder != .orderedSame {
      return nameOrder == .orderedAscending
    }
    return lhs.id < rhs.id
  }

  private func liveBlockReason(for item: WorktreeStorageItem, in workspace: Workspace?) -> String? {
    if item.isMainCheckout {
      return WorktreeStorageScanner.RemovalError.mainCheckoutProtected.localizedDescription
    }
    if let workspace {
      if !workspace.runningAgents(in: item.path).isEmpty {
        return WorktreeStorageScanner.RemovalError.activeAgentRunning.localizedDescription
      }
      if let local = workspace.local, Self.hasLiveTerminal(at: item.path, in: local) {
        return WorktreeStorageScanner.RemovalError.liveTerminalOpen.localizedDescription
      }
    }
    if item.hasActiveAgent {
      return WorktreeStorageScanner.RemovalError.activeAgentRunning.localizedDescription
    }
    if item.hasLiveTerminal {
      return WorktreeStorageScanner.RemovalError.liveTerminalOpen.localizedDescription
    }
    if isMeasuring(item) {
      return Self.measuringDeletionBlockReason
    }
    return nil
  }

  static func hasLiveTerminal(at path: String, in local: LocalWorkspace) -> Bool {
    local.sessions.contains { shell in
      !local.hasEnded(shell) && (shell.folder == path || local.workingDirectory(for: shell) == path)
    }
  }

  static func candidates(from workspace: Workspace) -> [WorktreeStorageScanner.Candidate] {
    guard let local = workspace.local else { return [] }
    var list: [WorktreeStorageScanner.Candidate] = []
    for repo in local.repos where repo.kind == .git {
      let trees = repo.worktrees ?? [WorktreeEntry(path: repo.id, branch: nil, isMain: true)]
      for tree in trees {
        let pr = workspace.pullRequest(
          for: WorktreeRow(path: tree.path, branch: tree.branch, isDefault: tree.isMain, title: tree.branch ?? ""),
          repository: repo.id
        )
        list.append(WorktreeStorageScanner.Candidate(
          repositoryRoot: repo.id,
          repositoryName: repo.name,
          path: tree.path,
          branch: tree.branch,
          isMainCheckout: tree.isMain,
          pullRequest: pr,
          activeAgents: workspace.runningAgents(in: tree.path),
          hasLiveTerminal: hasLiveTerminal(at: tree.path, in: local)
        ))
      }
    }
    return list
  }
}
