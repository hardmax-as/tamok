import Foundation
import Observation

/// Observable state store for the Mac Workspace Changes / Diff inspector.
/// Cancels in-flight loads when switching worktrees or scopes so stale results never overwrite active state.
@Observable
final class WorktreeDiffStore {
  enum State: Equatable {
    case idle
    case loading
    case notGitRepository
    case onDefaultBranch(branch: String)
    case noBaseBranch(String)
    case empty(branch: String?, baseRef: String?)
    case loaded(WorktreeDiffSummary)
    case failed(String)
  }

  private(set) var scope: WorktreeDiffScope = .workingTree
  private(set) var root: String?
  private(set) var state: State = .idle
  private(set) var selectedPath: String?
  private(set) var selectedDiff: WorktreeFileDiffContent?
  private(set) var loading = false
  /// Unified or side-by-side; kept across file switches.
  var layoutMode: DiffLayoutMode = .unified
  /// Files marked reviewed with `m`, keyed by scope + path; a changed fingerprint means "not reviewed".
  private(set) var reviewed: [String: DiffReviewFingerprint] = [:]
  /// Path of a per-file Stage / Unstage / Discard action in flight.
  private(set) var fileActionPath: String?
  private(set) var fileActionError: String?

  @ObservationIgnored private let limits: WorktreeDiffLimits
  @ObservationIgnored private var configuredBaseBranch: String?
  @ObservationIgnored private var pendingSelectionPath: String?
  @ObservationIgnored private var listGeneration = 0
  @ObservationIgnored private var diffGeneration = 0
  @ObservationIgnored private var listTask: Task<Void, Never>?
  @ObservationIgnored private var diffTask: Task<Void, Never>?

  init(limits: WorktreeDiffLimits = .default) {
    self.limits = limits
  }

  var summary: WorktreeDiffSummary? {
    if case let .loaded(summary) = state {
      return summary
    }
    return nil
  }

  var selectedFile: WorktreeDiffFile? {
    guard let selectedPath, let summary else { return nil }
    return summary.files.first { $0.path == selectedPath }
  }

  /// Requests that a specific file path be selected in Working Tree scope (e.g. from "View Diff" in Files).
  func requestSelection(_ relativePath: String) {
    let cleaned = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
    guard WorktreeDiffScrubber.isSafeRelativePath(cleaned) else { return }
    pendingSelectionPath = cleaned
    if scope != .workingTree {
      scope = .workingTree
      if let root {
        let base = configuredBaseBranch
        Task { await load(root: root, configuredBaseBranch: base, force: true) }
      }
      return
    }
    if let summary, let match = summary.files.first(where: { $0.path == cleaned }) {
      pendingSelectionPath = nil
      selectFile(match)
    }
  }

  /// Switches between Working Tree and Branch scope and reloads for the active worktree.
  func setScope(_ next: WorktreeDiffScope, configuredBaseBranch: String? = nil) async {
    guard next != scope else { return }
    scope = next
    pendingSelectionPath = nil
    let base = configuredBaseBranch ?? self.configuredBaseBranch
    if let root {
      await load(root: root, configuredBaseBranch: base, force: true)
    }
  }

  /// Loads changed files for `newRoot` in the active scope, cancelling any stale in-flight load.
  func load(root newRoot: String?, configuredBaseBranch: String? = nil, force: Bool = false) async {
    self.configuredBaseBranch = configuredBaseBranch
    guard let newRoot, LocalRepositories.directoryExists(newRoot) else {
      reset()
      return
    }
    let canonical = WorktreeDirectoryReader.strictRealpath(newRoot) ?? newRoot
    if !force, root == canonical, state != .idle, state != .loading {
      if let pending = pendingSelectionPath, let match = summary?.files.first(where: { $0.path == pending }) {
        pendingSelectionPath = nil
        selectFile(match)
      }
      return
    }
    cancelInFlight()
    listGeneration += 1
    let started = listGeneration
    let activeScope = scope
    let limits = limits
    let switchedRoot = root != canonical
    root = canonical
    if switchedRoot {
      reviewed = [:]
      fileActionError = nil
      selectedPath = nil
      selectedDiff = nil
      state = .loading
    } else if state == .idle {
      state = .loading
    }
    loading = true

    let task = Task { [weak self] in
      let outcome = await WorktreeDiffReader.loadSummary(
        root: canonical,
        scope: activeScope,
        configuredBaseBranch: configuredBaseBranch,
        limits: limits
      )
      guard !Task.isCancelled, let self, listGeneration == started else { return }
      applySummaryOutcome(outcome)
    }
    listTask = task
    await task.value
  }

  /// Refreshes the active worktree and scope, keeping selection if the file is still changed.
  func refresh(configuredBaseBranch: String? = nil) async {
    await load(root: root, configuredBaseBranch: configuredBaseBranch ?? self.configuredBaseBranch, force: true)
  }

  /// Selects a changed file and loads its unified diff off MainActor.
  func selectFile(_ file: WorktreeDiffFile) {
    guard let root, let summary else { return }
    diffTask?.cancel()
    diffGeneration += 1
    let started = diffGeneration
    selectedPath = file.path
    selectedDiff = .loading
    let request = WorktreeFileDiffRequest(
      root: root,
      file: file,
      scope: summary.scope,
      mergeBase: summary.mergeBase,
      unborn: summary.unborn,
      limits: limits
    )
    diffTask = Task { [weak self] in
      let content = await WorktreeDiffReader.loadFileDiff(request)
      guard !Task.isCancelled, let self, diffGeneration == started, selectedPath == file.path else { return }
      selectedDiff = content
    }
  }

  /// Awaits the currently running file diff load (useful in deterministic tests).
  func waitForSelectedDiff() async {
    await diffTask?.value
  }

  func isReviewed(_ file: WorktreeDiffFile) -> Bool {
    reviewed[reviewKey(file.path)] == DiffReviewFingerprint(file)
  }

  /// Number of listed files currently marked reviewed (and unchanged since).
  var reviewedCount: Int {
    summary?.files.filter(isReviewed).count ?? 0
  }

  func toggleReviewed(_ file: WorktreeDiffFile) {
    let key = reviewKey(file.path)
    if isReviewed(file) {
      reviewed.removeValue(forKey: key)
    } else {
      reviewed[key] = DiffReviewFingerprint(file)
    }
  }

  /// Runs one explicit Stage / Unstage / Discard on a Working Tree file, then refreshes the list.
  @discardableResult
  func perform(_ action: WorktreeFileAction, on file: WorktreeDiffFile) async -> Bool {
    guard let root, scope == .workingTree, fileActionPath == nil else { return false }
    fileActionPath = file.path
    fileActionError = nil
    let result = await WorktreeDiffFileActions.run(action, file: file, root: root)
    fileActionPath = nil
    if case let .failure(message) = result {
      fileActionError = message
    }
    await refresh()
    return result == .success
  }

  func dismissFileActionError() {
    fileActionError = nil
  }

  private func reviewKey(_ path: String) -> String {
    "\(scope.rawValue)\u{0}\(path)"
  }

  func reset() {
    cancelInFlight()
    reviewed = [:]
    fileActionError = nil
    listGeneration += 1
    diffGeneration += 1
    root = nil
    state = .idle
    selectedPath = nil
    selectedDiff = nil
    pendingSelectionPath = nil
    loading = false
  }

  private func applySummaryOutcome(_ outcome: WorktreeDiffLoadResult) {
    loading = false
    switch outcome {
    case .notGitRepository:
      state = .notGitRepository
      clearSelection()
    case let .onDefaultBranch(branch):
      state = .onDefaultBranch(branch: branch)
      clearSelection()
    case let .noBaseBranch(message):
      state = .noBaseBranch(message)
      clearSelection()
    case let .empty(branch, baseRef):
      state = .empty(branch: branch, baseRef: baseRef)
      clearSelection()
    case let .failed(message):
      state = .failed(message)
      clearSelection()
    case let .loaded(summary):
      state = .loaded(summary)
      let targetPath = pendingSelectionPath ?? selectedPath
      pendingSelectionPath = nil
      if let targetPath, let match = summary.files.first(where: { $0.path == targetPath }) {
        selectFile(match)
      } else if let first = summary.files.first {
        selectFile(first)
      } else {
        clearSelection()
      }
    }
  }

  private func clearSelection() {
    diffTask?.cancel()
    diffTask = nil
    diffGeneration += 1
    selectedPath = nil
    selectedDiff = nil
  }

  private func cancelInFlight() {
    listTask?.cancel()
    listTask = nil
    diffTask?.cancel()
    diffTask = nil
  }
}
