import Foundation
import Synchronization
@testable import TamokWorkspace
import Testing

/// Records which checkouts a refresh read, from the reader's concurrent tasks.
private final class ReadLog: Sendable {
  let paths = Mutex<[String]>([])

  var reader: @Sendable (String) async -> LineChanges? {
    { path in
      self.paths.withLock { $0.append(path) }
      return LineChanges(added: 1, removed: 0)
    }
  }

  func take() -> Set<String> {
    paths.withLock { paths in
      defer { paths.removeAll() }
      return Set(paths)
    }
  }
}

@Suite(.timeLimit(.minutes(5)))
struct CheckoutChangesTests {
  @Test func eventsReachOnlyTheCheckoutsTheyCanChange() {
    let layout = CheckoutLayout(["/r/main", "/r/trees/linked"]) { checkout in
      checkout == "/r/trees/linked" ? "/r/main/.git/worktrees/linked" : nil
    }
    #expect(layout.checkouts(touchedBy: "/r/main/Sources/") == ["/r/main"])
    #expect(layout.checkouts(touchedBy: "/r/main/.git/") == ["/r/main"])
    #expect(layout.checkouts(touchedBy: "/r/main/.git/worktrees/linked/") == ["/r/trees/linked"])
    #expect(layout.checkouts(touchedBy: "/r/trees/linked/notes") == ["/r/trees/linked"])
    // A branch moving in the shared refs can change every checkout's diff against HEAD.
    #expect(layout.checkouts(touchedBy: "/r/main/.git/refs/heads/") == ["/r/main", "/r/trees/linked"])
    #expect(layout.checkouts(touchedBy: "/r/main/.git/objects/ab/").isEmpty)
    #expect(layout.checkouts(touchedBy: "/r/main/.git/logs/refs/heads/").isEmpty)
    #expect(layout.checkouts(touchedBy: "/r/mainline/").isEmpty)
    #expect(layout.watchedFolders == ["/r/main", "/r/main/.git/worktrees/linked", "/r/trees/linked"])
  }

  @Test func refreshWaitsForAVisibleWindow() async throws {
    let root = URL(filePath: "/private/tmp/visible-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let fixture = try WorktreeFixture(root: root)
    let defaults = try #require(UserDefaults(suiteName: "local.tamok.test." + UUID().uuidString))
    let local = LocalWorkspace(defaults: defaults, home: root)
    await local.refreshRepositories()
    let (shown, show) = AsyncStream.makeStream(of: Void.self)
    local.checkoutRefresh.untilVisible = {
      for await _ in shown {
        return
      }
    }
    let log = ReadLog()
    let refresh = Task { await local.refreshChanges(read: log.reader) }
    try await Task.sleep(for: .milliseconds(300))
    #expect(log.take().isEmpty)
    show.yield()
    await refresh.value
    let checkouts = Set([fixture.main.path, fixture.sibling.path].map(LocalRepositories.resolvedPath))
    #expect(log.take() == checkouts)
    #expect(local.changes.count == 2)
  }

  /// Uses the real FSEvents stream. Events from creating the fixture, or a late batch from one step, can arrive
  /// after a refresh has already read. Each step therefore waits until its checkout is read and refreshes go
  /// quiet, so a late event never lands in the next step.
  @Test func refreshReadsOnlyCheckoutsWithFileEvents() async throws {
    let root = URL(filePath: "/private/tmp/events-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let fixture = try WorktreeFixture(root: root)
    let defaults = try #require(UserDefaults(suiteName: "local.tamok.test." + UUID().uuidString))
    let local = LocalWorkspace(defaults: defaults, home: root)
    local.checkoutRefresh.untilVisible = {}
    await local.refreshRepositories()
    let main = LocalRepositories.resolvedPath(fixture.main.path)
    let sibling = LocalRepositories.resolvedPath(fixture.sibling.path)
    let log = ReadLog()
    await local.refreshChanges(read: log.reader)
    #expect(log.take() == [main, sibling])
    // A watcher that read every checkout on each refresh would never go quiet.
    _ = try await readsUntilQuiet(local, log, including: [])

    try fixture.write("edited", at: fixture.sibling.appending(path: "untracked"))
    #expect(try await readsUntilQuiet(local, log, including: [sibling]) == [sibling])

    // Staging in the main checkout writes its index under .git.
    try fixture.git(["add", "notes"])
    #expect(try await readsUntilQuiet(local, log, including: [main]) == [main])
  }
}

extension CheckoutChangesTests {
  /// The stream delivers a change after its one-second latency, and later on a busy Mac.
  private static let quiet: Duration = .seconds(3)

  /// Refreshes until every checkout in `expected` has been read and no refresh has read anything for `quiet`.
  /// Returns every checkout read meanwhile.
  private func readsUntilQuiet(
    _ local: LocalWorkspace, _ log: ReadLog, including expected: Set<String>,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async throws -> Set<String> {
    let deadline = ContinuousClock.now + Readiness.deadline
    var read: Set<String> = []
    var lastRead = ContinuousClock.now
    while !read.isSuperset(of: expected) || ContinuousClock.now - lastRead < Self.quiet {
      try #require(
        ContinuousClock.now < deadline, "Timed out after \(Readiness.deadline) with \(read)",
        sourceLocation: sourceLocation
      )
      try await Task.sleep(for: .milliseconds(200))
      await local.refreshChanges(read: log.reader)
      let batch = log.take()
      if !batch.isEmpty {
        read.formUnion(batch)
        lastRead = .now
      }
    }
    return read
  }
}
