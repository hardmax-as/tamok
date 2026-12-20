import AppKit
import Foundation
import os
import SwiftUI
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// Unit tests for on-demand Worktree Disk Usage & Safe Cleanup (`TAM-248`) using real temporary Git worktrees.
@MainActor
@Suite(.timeLimit(.minutes(5)))
struct WorktreeCleanupTests {
  @Test func scannerMeasuresDiskUsageDetectsDirtyFilesAndIgnoresSymlinks() throws {
    let root = URL(filePath: "/private/tmp/tamok-wt-cleanup-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let fixture = try WorktreeFixture(root: root)

    // Add a real payload file and a symlink to an outside file inside the sibling worktree.
    let outside = root.appending(path: "outside-big.bin")
    try Data(repeating: 0x55, count: 65536).write(to: outside)
    let payload = fixture.sibling.appending(path: "payload.bin")
    try Data(repeating: 0x42, count: 16384).write(to: payload)
    try FileManager.default.createSymbolicLink(
      at: fixture.sibling.appending(path: "linked.bin"),
      withDestinationURL: outside
    )

    let bytes = WorktreeStorageScanner.diskUsageBytes(at: fixture.sibling.path)
    #expect(bytes >= 16384)
    #expect(bytes < 65536, "symlinks must never inflate worktree disk usage")

    // Dirty detection picks up the fixture's modified main file plus the untracked payload and symlink in sibling.
    let dirty = try #require(WorktreeStorageScanner.dirtyFileCount(at: fixture.sibling.path))
    #expect(dirty >= 3)
    #expect(WorktreeStorageScanner.dirtyFileCount(at: fixture.main.path) == 1)
    #expect(WorktreeStorageScanner.lastActivityDate(at: fixture.main.path) != nil)
    #expect(!WorktreeStorageFormatter.bytes(bytes).isEmpty)

    // Root symlink guard returns 0 instead of traversing symlinked targets.
    let rootLink = root.appending(path: "symlink-root")
    try FileManager.default.createSymbolicLink(at: rootLink, withDestinationURL: fixture.sibling)
    #expect(WorktreeStorageScanner.diskUsageBytes(at: rootLink.path) == 0)

    // Fail-closed: non-git path returns nil (treated conservatively as requiring dirty confirmation).
    let nonGit = root.appending(path: "not-a-repo")
    try FileManager.default.createDirectory(at: nonGit, withIntermediateDirectories: true)
    #expect(WorktreeStorageScanner.dirtyFileCount(at: nonGit.path) == nil)
    let unknownItem = makeItem(
      path: nonGit.path, repo: fixture.main, branch: "unknown", isMain: false, bytes: 0, dirty: nil
    )
    #expect(unknownItem.isDirty && unknownItem.dirtyStatusUnknown && unknownItem.requiresDirtyConfirmation)
  }

  @Test func mainCheckoutAndActiveAgentRefuseDeletion() async throws {
    let root = URL(filePath: "/private/tmp/tamok-wt-guard-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let fixture = try WorktreeFixture(root: root)

    let mainItem = makeItem(path: fixture.main.path, repo: fixture.main, branch: "main", isMain: true, bytes: 4096)
    #expect(!mainItem.canDelete)
    #expect(mainItem.deletionBlockReason == "The default checkout cannot be deleted.")

    let model = WorktreeCleanupModel()
    model.load(items: [mainItem])
    model.requestDelete(mainItem)
    #expect(model.pendingDeletion == nil && model.errorMessage == mainItem.deletionBlockReason)
    await #expect(throws: WorktreeStorageScanner.RemovalError.mainCheckoutProtected) {
      try await WorktreeStorageScanner.removeWorktree(mainItem, confirmDirty: true)
    }
    #expect(FileManager.default.fileExists(atPath: fixture.main.path))

    let activeAgent = makeItem(
      path: fixture.sibling.path, repo: fixture.main, branch: "other", isMain: false, bytes: 8192,
      agents: [.claude], hasLiveTerminal: true
    )
    #expect(!activeAgent.canDelete)
    #expect(activeAgent.deletionBlockReason == "Stop the running agent in this worktree before deleting it.")
    model.requestDelete(activeAgent)
    #expect(model.pendingDeletion == nil)
    await #expect(throws: WorktreeStorageScanner.RemovalError.activeAgentRunning) {
      try await WorktreeStorageScanner.removeWorktree(activeAgent, confirmDirty: true)
    }
    #expect(FileManager.default.fileExists(atPath: fixture.sibling.path))
  }

  @Test func cleanWorktreeSortsAndRemovesSafelyAfterConfirmation() async throws {
    let root = URL(filePath: "/private/tmp/tamok-wt-safe-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let fixture = try WorktreeFixture(root: root)
    // Remove the fixture's default untracked file so sibling is genuinely clean.
    try? FileManager.default.removeItem(at: fixture.sibling.appending(path: "untracked"))
    #expect(WorktreeStorageScanner.dirtyFileCount(at: fixture.sibling.path) == 0)

    let mainItem = makeItem(path: fixture.main.path, repo: fixture.main, branch: "main", isMain: true, bytes: 4096)
    let cleanSibling = makeItem(
      path: fixture.sibling.path, repo: fixture.main, branch: "other", isMain: false, bytes: 8192,
      pr: PullRequestBadge(number: 42, state: .merged, checks: .passing, url: nil, title: "Done")
    )
    let model = WorktreeCleanupModel()
    model.load(items: [mainItem, cleanSibling])
    #expect(model.sortedItems.map(\.id) == [cleanSibling.id, mainItem.id])
    model.sortOrder = .byRepository
    #expect(model.sortedItems.map(\.id) == [mainItem.id, cleanSibling.id])

    model.requestDelete(cleanSibling)
    #expect(model.pendingDeletion == cleanSibling)
    let removed = await model.confirmDelete(cleanSibling, allowDirty: false, in: nil)
    #expect(removed)
    #expect(!FileManager.default.fileExists(atPath: fixture.sibling.path))
    #expect(model.items.map(\.id) == [mainItem.id])
  }

  private func makeItem(
    path: String,
    repo: URL,
    branch: String,
    isMain: Bool,
    bytes: UInt64,
    dirty: Int? = 0,
    pr: PullRequestBadge? = nil,
    agents: [AgentIdentity.Mark] = [],
    hasLiveTerminal: Bool = false
  ) -> WorktreeStorageItem {
    WorktreeStorageItem(
      id: path, repositoryRoot: repo.path, repositoryName: repo.lastPathComponent, path: path,
      branch: branch, isMainCheckout: isMain, diskBytes: bytes, lastActivity: Date(),
      dirtyFileCount: dirty, pullRequest: pr, activeAgents: agents, hasLiveTerminal: hasLiveTerminal
    )
  }

  @Test func dirtyWorktreeRequiresExtraConfirmationBeforeRemoval() async throws {
    let root = URL(filePath: "/private/tmp/tamok-wt-dirty-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let fixture = try WorktreeFixture(root: root)
    try? FileManager.default.removeItem(at: fixture.sibling.appending(path: "untracked"))

    try Data("uncommitted work\n".utf8).write(to: fixture.sibling.appending(path: "draft.txt"))
    let dirtyCount = try #require(WorktreeStorageScanner.dirtyFileCount(at: fixture.sibling.path))
    #expect(dirtyCount == 1)

    let dirtyItem = makeItem(
      path: fixture.sibling.path, repo: fixture.main, branch: "other", isMain: false, bytes: 4096, dirty: dirtyCount
    )
    #expect(dirtyItem.canDelete && dirtyItem.requiresDirtyConfirmation)

    // Scanner refuses without confirmDirty = true.
    await #expect(throws: WorktreeStorageScanner.RemovalError.dirtyConfirmationRequired(count: 1)) {
      try await WorktreeStorageScanner.removeWorktree(dirtyItem, confirmDirty: false)
    }
    #expect(FileManager.default.fileExists(atPath: fixture.sibling.path))

    // Model first moves to confirmingDirtyDeletion instead of deleting immediately.
    let model = WorktreeCleanupModel()
    model.load(items: [dirtyItem])
    let firstAttempt = await model.confirmDelete(dirtyItem, allowDirty: false, in: nil)
    #expect(!firstAttempt)
    #expect(model.confirmingDirtyDeletion == dirtyItem)
    #expect(FileManager.default.fileExists(atPath: fixture.sibling.path))

    // Explicit second confirmation (allowDirty: true) removes the dirty worktree safely.
    let secondAttempt = await model.confirmDelete(dirtyItem, allowDirty: true, in: nil)
    #expect(secondAttempt)
    #expect(!FileManager.default.fileExists(atPath: fixture.sibling.path))
    #expect(model.items.isEmpty)
  }

  @Test func cleanupSheetHostsCleanly() {
    let workspace = Workspace()
    let model = WorktreeCleanupModel()
    let view = NSHostingView(rootView: WorktreeCleanupSheet(workspace: workspace, model: model) {})
    view.frame = NSRect(x: 0, y: 0, width: 640, height: 420)
    view.layoutSubtreeIfNeeded()
    #expect(view.fittingSize.height > 0)
  }

  @Test func liveTerminalBlocksDeletionInModelScannerAndWorkspaceRecheck() async throws {
    let domain = UUID().uuidString
    let root = URL(filePath: "/private/tmp/tamok-wt-term-\(domain)")
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer {
      defaults.removePersistentDomain(forName: domain)
      try? FileManager.default.removeItem(at: root)
    }
    let fixture = try WorktreeFixture(root: root)
    try? FileManager.default.removeItem(at: fixture.sibling.appending(path: "untracked"))

    // 1. Item flagged with hasLiveTerminal blocks UI deletion and scanner removal.
    let liveItem = makeItem(
      path: fixture.sibling.path, repo: fixture.main, branch: "other", isMain: false, bytes: 4096,
      hasLiveTerminal: true
    )
    #expect(!liveItem.canDelete)
    #expect(liveItem.deletionBlockReason == "Close open terminals in this worktree before deleting it.")
    let model = WorktreeCleanupModel()
    model.load(items: [liveItem])
    model.requestDelete(liveItem)
    #expect(model.pendingDeletion == nil && model.errorMessage == liveItem.deletionBlockReason)
    await #expect(throws: WorktreeStorageScanner.RemovalError.liveTerminalOpen) {
      try await WorktreeStorageScanner.removeWorktree(liveItem, confirmDirty: true)
    }
    #expect(FileManager.default.fileExists(atPath: fixture.sibling.path))

    // 2. Even a stale item with hasLiveTerminal == false is blocked by confirmDelete's live workspace re-check.
    let shell = LocalShell(id: UUID(), folder: fixture.sibling.path)
    try defaults.set(JSONEncoder().encode([shell]), forKey: "local.sessions")
    let local = LocalWorkspace(defaults: defaults, home: root, zmxCandidates: [])
    let workspace = Workspace(local: local)
    let staleClean = makeItem(
      path: fixture.sibling.path, repo: fixture.main, branch: "other", isMain: false, bytes: 4096,
      hasLiveTerminal: false
    )
    model.load(items: [staleClean])
    let deleted = await model.confirmDelete(staleClean, allowDirty: false, in: workspace)
    #expect(!deleted)
    #expect(model.errorMessage == WorktreeStorageScanner.RemovalError.liveTerminalOpen.localizedDescription)
    #expect(FileManager.default.fileExists(atPath: fixture.sibling.path))
  }

  @Test func boundedCommandDrainsLargeStderrWithoutDeadlockAndEnforcesTimeout() {
    // 128 KiB > OS 64 KiB pipe buffer: must drain cleanly via ProcessLaunch.pipe() + poll without deadlocking.
    let large = WorktreeStorageScanner.runBoundedCommand(
      executable: "/bin/sh",
      args: ["-c", "head -c 131072 /dev/zero | tr '\\0' 'e' >&2; exit 7"],
      timeout: 5,
      maxCapturedStderr: 2048
    )
    #expect(large.status == 7)
    #expect(large.stderr.utf8.count == 2048)

    // Bounded timeout terminates a stalled child promptly.
    let timedOut = WorktreeStorageScanner.runBoundedCommand(
      executable: "/bin/sleep",
      args: ["5"],
      timeout: 0.25
    )
    #expect(timedOut.status == -1)
    #expect(timedOut.stderr.contains("Timed out"))
  }
}

extension WorktreeCleanupTests {
  @Test func progressiveScanPopulatesPlaceholdersImmediatelyAndStreamsIncrementally() async throws {
    let (stream, continuation) = AsyncStream.makeStream(of: WorktreeStorageItem.self)
    let repo = URL(filePath: "/tmp/repo-stream")
    let main = makeCandidate(path: "\(repo.path)/main", repo: repo, branch: "main", isMain: true)
    let clean = makeCandidate(path: "\(repo.path)/feat-clean", repo: repo, branch: "feat-clean")
    let agent = makeCandidate(path: "\(repo.path)/feat-agent", repo: repo, branch: "feat-agent", agents: [.claude])
    let model = WorktreeCleanupModel { _ in stream }
    let scanTask = try #require(model.startScan(candidates: [main, clean, agent]))

    #expect(model.isScanning && model.items.count == 3 && model.measuredCount == 0 && model.totalBytes == 0)
    #expect(model.statusSummary.contains("Scanning 0 of 3 worktrees"))
    let pending = try #require(model.items.first { $0.id == clean.path })
    #expect(model.isMeasuring(pending) && !model.canDelete(pending))
    #expect(model.deletionBlockReason(for: pending) == WorktreeCleanupModel.measuringDeletionBlockReason)

    let measuredClean = measuredItem(for: clean, bytes: 16384)
    continuation.yield(measuredClean)
    await waitUntil { model.measuredCount == 1 }
    #expect(model.isScanning && model.totalBytes == 16384 && model.sortedItems.first?.id == clean.path)
    #expect(!model.isMeasuring(measuredClean) && model.canDelete(measuredClean))

    continuation.yield(measuredItem(for: main, bytes: 4096))
    continuation.yield(measuredItem(for: agent, bytes: 32768))
    continuation.finish()
    await scanTask.value

    #expect(!model.isScanning && model.measuredCount == 3 && model.totalBytes == 53248)
    #expect(model.sortedItems.map(\.id) == [agent.path, clean.path, main.path])
    #expect(model.statusSummary.contains("3 worktrees") && model.statusSummary.contains("total"))
  }

  @Test func deletionBlockedWhileMeasuringAndEnabledOnceMeasuredClean() async throws {
    let root = URL(filePath: "/private/tmp/tamok-wt-stream-delete-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let fixture = try WorktreeFixture(root: root)
    try? FileManager.default.removeItem(at: fixture.sibling.appending(path: "untracked"))

    let (stream, continuation) = AsyncStream.makeStream(of: WorktreeStorageItem.self)
    let sibling = makeCandidate(path: fixture.sibling.path, repo: fixture.main, branch: "other")
    let main = makeCandidate(path: fixture.main.path, repo: fixture.main, branch: "main", isMain: true)
    let model = WorktreeCleanupModel { _ in stream }
    let scanTask = try #require(model.startScan(candidates: [main, sibling]))

    let pending = try #require(model.items.first { $0.id == sibling.path })
    #expect(model.isMeasuring(pending) && !model.canDelete(pending))
    model.requestDelete(pending)
    #expect(model.pendingDeletion == nil && model.errorMessage == WorktreeCleanupModel.measuringDeletionBlockReason)
    #expect(await !model.confirmDelete(pending, allowDirty: true, in: nil))
    #expect(FileManager.default.fileExists(atPath: sibling.path))

    continuation.yield(measuredItem(for: sibling, bytes: 8192))
    await waitUntil { model.measuredCount == 1 }
    let measured = try #require(model.items.first { $0.id == sibling.path })
    #expect(model.canDelete(measured))
    model.requestDelete(measured)
    #expect(model.pendingDeletion == measured)
    #expect(await model.confirmDelete(measured, allowDirty: false, in: nil))
    #expect(!FileManager.default.fileExists(atPath: sibling.path))
    continuation.finish()
    await scanTask.value
  }

  @Test func cancellationAndRefreshStopInFlightScanWithoutMutatingState() async throws {
    let repo = URL(filePath: "/tmp/repo-cancel")
    let first = makeCandidate(path: "\(repo.path)/wt-a", repo: repo, branch: "wt-a")
    let second = makeCandidate(path: "\(repo.path)/wt-b", repo: repo, branch: "wt-b")
    let (s1, c1) = AsyncStream.makeStream(of: WorktreeStorageItem.self)
    let (s2, c2) = AsyncStream.makeStream(of: WorktreeStorageItem.self)
    let (s3, c3) = AsyncStream.makeStream(of: WorktreeStorageItem.self)
    let terminated1 = OSAllocatedUnfairLock(initialState: false)
    let terminated2 = OSAllocatedUnfairLock(initialState: false)
    c1.onTermination = { _ in terminated1.withLock { $0 = true } }
    c2.onTermination = { _ in terminated2.withLock { $0 = true } }
    let queue = OSAllocatedUnfairLock(initialState: [s1, s2, s3])
    let model = WorktreeCleanupModel { _ in queue.withLock { $0.removeFirst() } }

    let task1 = Task { await model.scan(candidates: [first, second]) }
    await waitUntil { model.isScanning && model.items.count == 2 }
    c1.yield(measuredItem(for: first, bytes: 8192))
    await waitUntil { model.measuredCount == 1 }
    task1.cancel()
    await task1.value
    await waitUntil { terminated1.withLock { $0 } }
    #expect(!model.isScanning && terminated1.withLock { $0 })
    c1.yield(measuredItem(for: second, bytes: 99999))
    c1.finish()
    await Task.yield()
    #expect(model.measuredCount == 1 && model.totalBytes == 8192)

    let task2 = try #require(model.startScan(candidates: [first]))
    let task3 = try #require(model.startScan(candidates: [first]))
    await task2.value
    await waitUntil { terminated2.withLock { $0 } }
    c2.yield(measuredItem(for: first, bytes: 77777))
    c2.finish()
    await Task.yield()
    #expect(terminated2.withLock { $0 } && model.measuredCount == 0 && model.totalBytes == 0)

    c3.yield(measuredItem(for: first, bytes: 12288))
    c3.finish()
    await task3.value
    #expect(!model.isScanning && model.measuredCount == 1 && model.totalBytes == 12288)
  }

  @Test func scannerStreamMeasuresRealWorktreesAndHonorsCancellation() async throws {
    let root = URL(filePath: "/private/tmp/tamok-wt-real-stream-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let fixture = try WorktreeFixture(root: root)
    let outsideDir = root.appending(path: "outside-dir")
    try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
    try Data(repeating: 0xAA, count: 131_072).write(to: outsideDir.appending(path: "huge.bin"))
    try FileManager.default.createSymbolicLink(
      at: fixture.sibling.appending(path: "linked-dir"), withDestinationURL: outsideDir
    )
    try Data(repeating: 0x33, count: 16384).write(to: fixture.sibling.appending(path: "local.bin"))
    #expect(WorktreeStorageScanner.diskUsageBytes(at: fixture.sibling.path, isCancelled: { true }) == 0)

    let candidates = [
      makeCandidate(path: fixture.main.path, repo: fixture.main, branch: "main", isMain: true),
      makeCandidate(path: fixture.sibling.path, repo: fixture.main, branch: "other"),
    ]
    var streamed: [WorktreeStorageItem] = []
    for await item in WorktreeStorageScanner.scanStream(candidates: candidates, maxConcurrency: 2) {
      streamed.append(item)
    }
    let sibling = try #require(streamed.first { $0.id == fixture.sibling.path })
    #expect(streamed.count == 2 && sibling.diskBytes >= 16384 && sibling.diskBytes < 131_072)
    #expect(sibling.dirtyFileCount != nil && sibling.lastActivity != nil)
  }
}

private extension WorktreeCleanupTests {
  func makeCandidate(
    path: String, repo: URL, branch: String, isMain: Bool = false, agents: [AgentIdentity.Mark] = []
  ) -> WorktreeStorageScanner.Candidate {
    WorktreeStorageScanner.Candidate(
      repositoryRoot: repo.path, repositoryName: repo.lastPathComponent, path: path, branch: branch,
      isMainCheckout: isMain, pullRequest: nil, activeAgents: agents, hasLiveTerminal: false
    )
  }

  func measuredItem(for candidate: WorktreeStorageScanner.Candidate, bytes: UInt64) -> WorktreeStorageItem {
    WorktreeStorageItem(
      id: candidate.path, repositoryRoot: candidate.repositoryRoot, repositoryName: candidate.repositoryName,
      path: candidate.path, branch: candidate.branch, isMainCheckout: candidate.isMainCheckout,
      diskBytes: bytes, lastActivity: Date(), dirtyFileCount: 0, pullRequest: candidate.pullRequest,
      activeAgents: candidate.activeAgents, hasLiveTerminal: candidate.hasLiveTerminal
    )
  }

  func waitUntil(maxYields: Int = 200, condition: () -> Bool) async {
    for _ in 0 ..< maxYields where !condition() {
      await Task.yield()
    }
  }
}
