import Foundation
import TamokProtocol

extension DemoHost {
  static func initialCleanupWorktrees(profile: DemoProfile, now: Date) -> [WorktreeCleanupItem] {
    profile == .laptop ? laptopCleanupWorktrees(now: now) : macMiniCleanupWorktrees(now: now)
  }

  private static func macMiniCleanupWorktrees(now: Date) -> [WorktreeCleanupItem] {
    [
      WorktreeCleanupItem(
        id: "/Users/demo/dev/engine",
        repositoryRoot: "/Users/demo/dev/engine",
        repositoryName: "engine",
        path: "/Users/demo/dev/engine",
        branch: "main",
        isMainCheckout: true,
        diskBytes: 640_000_000,
        lastActivity: now.addingTimeInterval(-3600),
        dirtyFileCount: 0
      ),
      WorktreeCleanupItem(
        id: "/Users/demo/.worktrees/engine/bench-simd",
        repositoryRoot: "/Users/demo/dev/engine",
        repositoryName: "engine",
        path: "/Users/demo/.worktrees/engine/bench-simd",
        branch: "bench/simd",
        isMainCheckout: false,
        diskBytes: 190_000_000,
        lastActivity: now.addingTimeInterval(-5 * 86400),
        dirtyFileCount: 0,
        pullRequest: PullRequestBadge(number: 88, state: .merged, title: "SIMD parser fast path")
      ),
    ]
  }

  private static func laptopCleanupWorktrees(now: Date) -> [WorktreeCleanupItem] {
    let shop = "/Users/demo/dev/shop"
    let api = "/Users/demo/dev/api"
    return [
      WorktreeCleanupItem(
        id: shop, repositoryRoot: shop, repositoryName: "shop", path: shop, branch: "main", isMainCheckout: true,
        diskBytes: 1_180_000_000, lastActivity: now.addingTimeInterval(-120), dirtyFileCount: 0,
        activeAgentNames: ["claude"], hasLiveTerminal: true
      ),
      WorktreeCleanupItem(
        id: "/Users/demo/.worktrees/shop/feat-oauth", repositoryRoot: shop, repositoryName: "shop",
        path: "/Users/demo/.worktrees/shop/feat-oauth", branch: "feat/oauth-pkce", isMainCheckout: false,
        diskBytes: 420_000_000, lastActivity: now.addingTimeInterval(-2 * 86400), dirtyFileCount: 0,
        pullRequest: PullRequestBadge(number: 142, state: .merged, title: "Switch checkout login to PKCE")
      ),
      WorktreeCleanupItem(
        id: "/Users/demo/.worktrees/shop/fix-tax", repositoryRoot: shop, repositoryName: "shop",
        path: "/Users/demo/.worktrees/shop/fix-tax", branch: "fix/vat-rounding", isMainCheckout: false,
        diskBytes: 285_000_000, lastActivity: now.addingTimeInterval(-18000), dirtyFileCount: 3,
        pullRequest: PullRequestBadge(number: 149, state: .open, title: "Fix VAT rounding on split orders")
      ),
      WorktreeCleanupItem(
        id: "/Users/demo/.worktrees/api/docs-v2", repositoryRoot: api, repositoryName: "api",
        path: "/Users/demo/.worktrees/api/docs-v2", branch: "docs/openapi-v2", isMainCheckout: false,
        diskBytes: 310_000_000, lastActivity: now.addingTimeInterval(-600), dirtyFileCount: 0,
        activeAgentNames: ["codex"], hasLiveTerminal: true
      ),
    ]
  }

  func handleWorktreeCleanup(_ frame: ClientFrame) async {
    switch frame {
    case let .readWorktreeCleanup(requestId):
      await handleReadWorktreeCleanup(requestId: requestId)
    case let .removeWorktree(requestId, repositoryRoot, path, confirmDirty):
      await handleRemoveWorktree(
        requestId: requestId, repositoryRoot: repositoryRoot, path: path, confirmDirty: confirmDirty
      )
    default:
      break
    }
  }

  func handleReadWorktreeCleanup(requestId: String) async {
    let report = WorktreeCleanupReport(items: cleanupWorktrees, scannedAt: Date(), truncated: false)
    await emit(.worktreeCleanup(requestId: requestId, report: report))
    await emit(.writeResult(requestId: requestId, error: nil))
  }

  func handleRemoveWorktree(
    requestId: String,
    repositoryRoot: String,
    path: String,
    confirmDirty: Bool
  ) async {
    guard let index = cleanupWorktrees.firstIndex(where: {
      $0.repositoryRoot == repositoryRoot && $0.path == path
    }) else {
      let error = WireError(code: .notSupported, message: "This worktree is not listed in the demo catalog.")
      await emit(.writeResult(requestId: requestId, error: error))
      return
    }
    let item = cleanupWorktrees[index]
    if let reason = item.deletionBlockReason {
      await emit(.writeResult(requestId: requestId, error: WireError(code: .refused, message: reason)))
      return
    }
    if item.isDirty, !confirmDirty {
      let count = item.dirtyFileCount ?? 0
      let noun = count == 1 ? "file" : "files"
      let message = "This worktree has \(count) uncommitted or untracked \(noun). Confirm before deleting."
      await emit(.writeResult(requestId: requestId, error: WireError(code: .refused, message: message)))
      return
    }
    cleanupWorktrees.remove(at: index)
    await emit(.writeResult(requestId: requestId, error: nil))
  }
}
