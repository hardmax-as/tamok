import Foundation
@testable import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct WorktreeCleanupFixtureTests {
  static let scannedAt = Date(timeIntervalSince1970: 1_765_728_000)

  static let clientFrames: [ClientFrame] = [
    .readWorktreeCleanup(requestId: "wt-read-1"),
    .removeWorktree(
      requestId: "wt-rm-1",
      repositoryRoot: "/Users/demo/dev/shop",
      path: "/Users/demo/.worktrees/shop/feat-auth",
      confirmDirty: false
    ),
    .removeWorktree(
      requestId: "wt-rm-2",
      repositoryRoot: "/Users/demo/dev/shop",
      path: "/Users/demo/.worktrees/shop/fix-checkout",
      confirmDirty: true
    ),
  ]

  static let serverFrame: ServerFrame = .worktreeCleanup(
    requestId: "wt-read-1",
    report: WorktreeCleanupReport(
      items: [
        WorktreeCleanupItem(
          id: "/Users/demo/dev/shop",
          repositoryRoot: "/Users/demo/dev/shop",
          repositoryName: "shop",
          path: "/Users/demo/dev/shop",
          branch: "main",
          isMainCheckout: true,
          diskBytes: 1_240_000_000,
          lastActivity: scannedAt.addingTimeInterval(-60),
          dirtyFileCount: 0,
          activeAgentNames: ["claude"],
          hasLiveTerminal: true
        ),
        WorktreeCleanupItem(
          id: "/Users/demo/.worktrees/shop/feat-auth",
          repositoryRoot: "/Users/demo/dev/shop",
          repositoryName: "shop",
          path: "/Users/demo/.worktrees/shop/feat-auth",
          branch: "feat/auth",
          isMainCheckout: false,
          diskBytes: 420_000_000,
          lastActivity: scannedAt.addingTimeInterval(-86400),
          dirtyFileCount: 0,
          pullRequest: PullRequestBadge(number: 42, state: .merged, title: "Add OAuth PKCE"),
          activeAgentNames: [],
          hasLiveTerminal: false
        ),
      ],
      scannedAt: scannedAt,
      truncated: false
    )
  )

  @Test func clientFramesMatchGoldenFixture() throws {
    try GoldenFixture.assert(Self.clientFrames, file: "client-worktree-cleanup.v1.json")
  }

  @Test func serverFrameMatchesGoldenFixture() throws {
    try GoldenFixture.assert(Self.serverFrame, file: "server-worktree-cleanup.v1.json")
  }

  @Test func olderHostsCanReadRequestId() throws {
    let encoded = try WireCoding.wireEncoder().encode(Self.clientFrames[0])
    #expect(ClientFrame.requestId(inUndecodable: encoded) == "wt-read-1")
    let removeEncoded = try WireCoding.wireEncoder().encode(Self.clientFrames[1])
    #expect(ClientFrame.requestId(inUndecodable: removeEncoded) == "wt-rm-1")
  }

  @Test func safetyPredicatesClassifyWorktrees() {
    guard case let .worktreeCleanup(_, report) = Self.serverFrame else {
      Issue.record("Expected worktreeCleanup frame")
      return
    }
    #expect(report.protectedItems.count == 1)
    #expect(report.protectedItems[0].isMainCheckout)
    #expect(report.protectedItems[0].deletionBlockReason != nil)
    #expect(report.safeToCleanItems.count == 1)
    #expect(report.safeToCleanItems[0].branch == "feat/auth")
    #expect(report.safeToCleanBytes == 420_000_000)
    #expect(report.otherRemovableItems.isEmpty)
  }
}
