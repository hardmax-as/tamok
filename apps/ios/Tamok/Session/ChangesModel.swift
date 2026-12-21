import Foundation
import Observation
import TamokClient
import TamokProtocol

/// Which changed file's diff the Changes tab opened (TAM-23).
struct DiffRoute: Hashable, Identifiable {
  let sessionId: String
  let path: String

  var id: String {
    sessionId + "/" + path
  }
}

/// The Changes tab and its commit box (TAM-23). Reads the worktree when the tab opens and every few seconds
/// while it shows; Commit and Push run only from their buttons, and on the default branch only after the second
/// confirmation. The ticked files are exactly what a commit takes; nothing is ticked until the user ticks it. A tick
/// covers the version of the file the user ticked (`ChangedFile.version`): when the file changes, the tick goes and
/// a note says so, and Commit sends the versions so the host refuses a file that changed since.
@Observable
final class ChangesModel {
  static let refreshInterval: Duration = .seconds(5)

  enum Confirmation: Identifiable {
    case commit
    case push

    var id: Self {
      self
    }
  }

  /// What the tab shows: the working tree with the commit box, or the whole pull request (TAM-54), read-only.
  enum Scope: String, CaseIterable, Identifiable {
    case workingTree = "Working tree"
    case wholePR = "Whole PR"

    var id: Self {
      self
    }
  }

  let sessionId: String
  let store: HostStore
  let client: (any HostClient)?

  var scope: Scope = .workingTree
  private(set) var branchDiffFinished = false
  private(set) var branchDiffError: String?
  var message = ""
  private(set) var ticked: Set<String> = []
  /// The version each ticked file had when it was ticked; absent for a host that sends no versions.
  private var tickedVersions: [String: String] = [:]
  /// "notes.md changed since you ticked it…" after a refresh removed ticks, until the next tick or commit.
  private(set) var untickedNote: String?
  var openDiff: DiffRoute?
  /// Inline review comments on this session's diffs, kept on the phone until Add to Reply (TAM-247).
  let reviewTray = DiffReviewTray()
  /// Set when Commit or Push needs the default-branch confirmation; the dialog shows while it is non-nil.
  var confirmation: Confirmation?
  private(set) var isCommitting = false
  private(set) var isPushing = false
  private(set) var requestFinished = false
  private(set) var errorMessage: String?
  /// "Committed 2 files", "Pushed" after a write, until the next one.
  private(set) var lastResult: String?

  init(sessionId: String, store: HostStore, client: (any HostClient)?) {
    self.sessionId = sessionId
    self.store = store
    self.client = client
  }

  var changes: WorktreeChanges? {
    store.changes(for: sessionId)
  }

  var isLoading: Bool {
    changes == nil && !requestFinished
  }

  /// Ticked files the latest changes still list, in list order: exactly what Commit sends.
  var tickedPaths: [String] {
    changes?.files.map(\.path).filter(ticked.contains) ?? []
  }

  func isTicked(_ path: String) -> Bool {
    ticked.contains(path)
  }

  func toggle(_ path: String) {
    untickedNote = nil
    if ticked.remove(path) == nil {
      ticked.insert(path)
      tickedVersions[path] = version(of: path)
    } else {
      tickedVersions[path] = nil
    }
  }

  /// Ticks every listed file, or none when all are ticked.
  func toggleAll() {
    untickedNote = nil
    let all = Set(changes?.files.map(\.path) ?? [])
    ticked = ticked.isSuperset(of: all) ? [] : all
    let versions = ticked.compactMap { path in version(of: path).map { (path, $0) } }
    tickedVersions = Dictionary(uniqueKeysWithValues: versions)
  }

  private func version(of path: String) -> String? {
    changes?.files.first { $0.path == path }?.version
  }

  var allTicked: Bool {
    guard let files = changes?.files, !files.isEmpty else { return false }
    return files.allSatisfy { ticked.contains($0.path) }
  }

  var isBusy: Bool {
    isCommitting || isPushing
  }

  var canCommit: Bool {
    guard let changes, store.connection.isLive, !isBusy, !changes.blocksWrites, requiredUpdate == nil else {
      return false
    }
    let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
    return !text.isEmpty && text.count <= WireLimits.maxCommitMessageCharacters && !tickedPaths.isEmpty
  }

  var canPush: Bool {
    guard let changes, store.connection.isLive, !isBusy, !changes.blocksWrites, changes.branch != nil,
          requiredUpdate == nil
    else {
      return false
    }
    return changes.upstream.map { $0.ahead > 0 } ?? true
  }

  func open(_ file: ChangedFile) {
    openDiff = DiffRoute(sessionId: sessionId, path: file.path)
  }

  func dismissError() {
    errorMessage = nil
  }

  // MARK: - Reads

  func load() async {
    guard let client else {
      errorMessage = ConnectionError.notConnected.message
      requestFinished = true
      return
    }
    do {
      try await client.readChanges(sessionId: sessionId)
      errorMessage = nil
    } catch where isBusy {
      // The host answers in order, so a refresh sent just before a long commit or push can time out behind it. The
      // write reports its own result; this would read as if it had failed.
    } catch {
      errorMessage = Self.describe(error)
    }
    requestFinished = true
    pruneTicks()
  }

  /// Loads what the scope shows, then reads it again every few seconds while the host is reachable; ends with
  /// the view's task, which restarts when the scope changes.
  func keepFresh() async {
    await loadVisible()
    while !Task.isCancelled {
      try? await Task.sleep(for: Self.refreshInterval)
      guard !Task.isCancelled else { return }
      if store.connection.isLive, !isBusy {
        await loadVisible()
      }
    }
  }

  private func loadVisible() async {
    switch scope {
    case .workingTree: await load()
    case .wholePR: await loadBranchDiff()
    }
  }

  // MARK: - Whole PR (TAM-54)

  var branchDiff: BranchDiff? {
    store.branchDiff(for: sessionId)
  }

  var isLoadingBranchDiff: Bool {
    branchDiff == nil && !branchDiffFinished
  }

  func loadBranchDiff() async {
    guard let client else {
      branchDiffError = ConnectionError.notConnected.message
      branchDiffFinished = true
      return
    }
    do {
      try await client.readBranchDiff(sessionId: sessionId)
      branchDiffError = nil
    } catch {
      branchDiffError = Self.describe(error)
    }
    branchDiffFinished = true
  }

  /// Drops ticks of files no longer listed, and of files whose version changed since they were ticked.
  private func pruneTicks() {
    let listed = Dictionary(
      (changes?.files ?? []).map { ($0.path, $0.version) }, uniquingKeysWith: { first, _ in first }
    )
    ticked.formIntersection(listed.keys)
    var changed: [String] = []
    for (path, seen) in tickedVersions {
      guard ticked.contains(path) else {
        tickedVersions[path] = nil
        continue
      }
      if let current = listed[path] ?? nil, current != seen {
        ticked.remove(path)
        tickedVersions[path] = nil
        changed.append(path)
      }
    }
    if let first = changed.sorted().first {
      let name = (first as NSString).lastPathComponent
      untickedNote = changed.count == 1
        ? "\(name) changed since you ticked it. Look at it again and tick it to commit it."
        : "\(name) and \(changed.count - 1) more changed since you ticked them. Look again and tick them to commit."
    }
  }

  // MARK: - Writes (only from a tap)

  /// The Commit button: on the default branch it asks first (`confirmation`), else it commits.
  func requestCommit() async {
    guard canCommit else { return }
    if changes?.isDefaultBranch == true {
      confirmation = .commit
    } else {
      await commit(confirmDefaultBranch: false)
    }
  }

  func requestPush() async {
    guard canPush else { return }
    if changes?.isDefaultBranch == true {
      confirmation = .push
    } else {
      await push(confirmDefaultBranch: false)
    }
  }

  /// The second confirmation's button.
  func confirm(_ kind: Confirmation) async {
    confirmation = nil
    switch kind {
    case .commit: await commit(confirmDefaultBranch: true)
    case .push: await push(confirmDefaultBranch: true)
    }
  }

  /// Sends each ticked file with the version the user ticked when the host sends versions, so a file that changed
  /// since is refused; an older host gets the paths alone.
  private func commit(confirmDefaultBranch: Bool) async {
    guard canCommit, let client else { return }
    let paths = tickedPaths
    let text = message
    let before = changes?.head
    let files = paths.compactMap { path in tickedVersions[path].map { CommitFile(path: path, version: $0) } }
    isCommitting = true
    untickedNote = nil
    // A new write starts from a clean slate: an older refresh's error is not about it.
    errorMessage = nil
    defer { isCommitting = false }
    do {
      if files.count == paths.count {
        try await client.commit(
          sessionId: sessionId, message: text, files: files, confirmDefaultBranch: confirmDefaultBranch
        )
      } else {
        try await client.commit(
          sessionId: sessionId, message: text, paths: paths, confirmDefaultBranch: confirmDefaultBranch
        )
      }
      errorMessage = nil
      lastResult = Self.result(files: paths.count, head: changes?.head, before: before)
      if message == text {
        message = ""
      }
      ticked.subtract(paths)
    } catch {
      errorMessage = Self.describe(error)
    }
    pruneTicks()
  }

  /// "Committed 2 files as 4f2a9c1: Fix the login redirect", or without the commit when the host did not name it.
  static func result(files: Int, head: CommitSummary?, before: CommitSummary?) -> String {
    let count = files == 1 ? "Committed 1 file" : "Committed \(files) files"
    guard let head, head != before else { return count }
    let subject = VTSanitizer.plainText(head.subject)
    return subject.isEmpty ? "\(count) as \(head.hash)" : "\(count) as \(head.hash): \(subject)"
  }

  private func push(confirmDefaultBranch: Bool) async {
    guard canPush, let client else { return }
    isPushing = true
    errorMessage = nil
    defer { isPushing = false }
    do {
      try await client.push(sessionId: sessionId, confirmDefaultBranch: confirmDefaultBranch)
      errorMessage = nil
      lastResult = "Pushed \(changes?.branch ?? "")"
    } catch {
      errorMessage = Self.describe(error)
    }
  }
}

extension ChangesModel {
  /// The version to install before Commit and Push work again; nil while nothing is required.
  var requiredUpdate: AppVersion? {
    store.writeGate.requiredVersion
  }
}

extension ChangesModel {
  static func describe(_ error: ConnectionError) -> String {
    switch error {
    case let .server(wire) where wire.code == .notSupported && wire.message.contains("worktree"):
      "This session's folder is not a git worktree."
    case let .server(wire) where wire.code == .notSupported:
      "This host can't show changes yet. Update tamok-host on the Mac."
    case let .server(wire) where wire.code == .adapterFailed && !wire.message.isEmpty:
      // The host's own words about git ("git took too long and was stopped."). The general text is about a terminal.
      String(wire.message.prefix(300))
    default:
      error.message
    }
  }
}
