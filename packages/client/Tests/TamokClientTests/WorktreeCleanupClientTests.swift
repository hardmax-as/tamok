import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct WorktreeCleanupClientTests {
  @Test @MainActor func demoHostScansAndEnforcesGuardsAndRemovesWorktrees() async throws {
    let demo = DemoHost(stepDelay: .milliseconds(10), liveInterval: .seconds(60))
    let store = HostStore()
    let connection = HostConnection(store: store, deviceId: "iphone-1", makeTransport: demo.transportFactory())
    await connection.start()
    defer { Task { await connection.stop() } }
    #expect(await connection.waitUntilLive(timeout: .seconds(5)))

    let initial = try await connection.readWorktreeCleanup()
    #expect(initial.items.count == 4)
    #expect(initial.safeToCleanItems.count == 1)
    #expect(initial.protectedItems.count == 2)

    // Protected main checkout is refused.
    let main = try #require(initial.items.first { $0.isMainCheckout })
    await #expect(throws: ConnectionError.self) {
      try await connection.removeWorktree(repositoryRoot: main.repositoryRoot, path: main.path, confirmDirty: true)
    }

    // Dirty worktree is refused without confirmDirty.
    let dirty = try #require(initial.items.first { $0.canDelete && $0.isDirty })
    await #expect(throws: ConnectionError.self) {
      try await connection.removeWorktree(repositoryRoot: dirty.repositoryRoot, path: dirty.path, confirmDirty: false)
    }

    // Safe clean worktree deletes with confirmDirty: false.
    let safe = try #require(initial.safeToCleanItems.first)
    try await connection.removeWorktree(repositoryRoot: safe.repositoryRoot, path: safe.path, confirmDirty: false)

    // Dirty worktree deletes with confirmDirty: true.
    try await connection.removeWorktree(repositoryRoot: dirty.repositoryRoot, path: dirty.path, confirmDirty: true)

    let after = try await connection.readWorktreeCleanup()
    #expect(after.items.count == 2)
    #expect(after.safeToCleanItems.isEmpty)
  }
}
