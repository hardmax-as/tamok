import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct SessionRegistryLoadTests {
  @Test func earlierLoadFinishingFirstWhileNewerLoadIsSuspendedStillStores() async {
    let source = GatedLoadSource(id: "gated")
    let registry = SessionRegistry(refreshInterval: .seconds(60))
    await registry.register(source)

    let first = Task { await registry.refreshAll() }
    await source.waitForDiscoverCall(count: 1)

    let second = Task { await registry.refresh(sourceID: "gated") }
    await source.waitForDiscoverCall(count: 2)

    await source.finish(call: 1, with: .success([Self.row(title: "First")]))
    await first.value
    #expect(await registry.session("gated:one")?.title == "First")
    #expect(await registry.inventories["gated"]?.complete == true)

    await source.finish(call: 2, with: .success([Self.row(title: "Second")]))
    await second.value
    #expect(await registry.session("gated:one")?.title == "Second")
  }

  @Test func olderInFlightLoadCannotClobberNewerStoredState() async {
    let source = GatedLoadSource(id: "gated")
    let registry = SessionRegistry(refreshInterval: .seconds(60))
    await registry.register(source)

    let older = Task { await registry.refresh(sourceID: "gated") }
    await source.waitForDiscoverCall(count: 1)

    let newer = Task { await registry.refresh(sourceID: "gated") }
    await source.waitForDiscoverCall(count: 2)

    await source.finish(call: 2, with: .success([Self.row(title: "Newer")]))
    await newer.value
    #expect(await registry.session("gated:one")?.title == "Newer")

    await source.finish(call: 1, with: .success([Self.row(title: "Stale")]))
    await older.value
    #expect(await registry.session("gated:one")?.title == "Newer")
  }

  @Test func latestFailureClearsInventoryAndBlocksOlderStaleLoadUntilNextScan() async {
    let source = GatedLoadSource(id: "gated")
    let registry = SessionRegistry(refreshInterval: .seconds(60))
    await registry.register(source)

    let initial = Task { await registry.refreshAll() }
    await source.waitForDiscoverCall(count: 1)
    await source.finish(call: 1, with: .success([Self.row(title: "Initial")]))
    await initial.value
    #expect(await registry.inventories["gated"]?.complete == true)

    let older = Task { await registry.refresh(sourceID: "gated") }
    await source.waitForDiscoverCall(count: 2)

    let failing = Task { await registry.refresh(sourceID: "gated") }
    await source.waitForDiscoverCall(count: 3)

    await source.finish(call: 3, with: .failure(SourceError.commandFailed("offline")))
    await failing.value
    #expect(await registry.inventories["gated"] == nil)

    await source.finish(call: 2, with: .success([Self.row(title: "Stale")]))
    await older.value
    #expect(await registry.inventories["gated"] == nil)
    #expect(await registry.session("gated:one")?.title == "Initial")

    let recovered = Task { await registry.refresh(sourceID: "gated") }
    await source.waitForDiscoverCall(count: 4)
    await source.finish(call: 4, with: .success([Self.row(title: "Recovered")]))
    await recovered.value
    #expect(await registry.inventories["gated"]?.complete == true)
    #expect(await registry.session("gated:one")?.title == "Recovered")
  }

  @Test func inFlightLoadCannotCommitAfterSourceIsRemovedOrReplaced() async {
    let first = GatedLoadSource(id: "gated")
    let registry = SessionRegistry(refreshInterval: .seconds(60))
    await registry.register(first)

    let stale = Task { await registry.refresh(sourceID: "gated") }
    await first.waitForDiscoverCall(count: 1)

    await registry.remove(sourceID: "gated")
    await first.finish(call: 1, with: .success([Self.row(title: "Ghost")]))
    await stale.value
    #expect(await registry.session("gated:one") == nil)
    #expect(await registry.inventories["gated"] == nil)

    let second = GatedLoadSource(id: "gated")
    await registry.register(second)
    let staleReplacement = Task { await registry.refresh(sourceID: "gated") }
    await second.waitForDiscoverCall(count: 1)

    let third = GatedLoadSource(id: "gated")
    await registry.register(third)
    await second.finish(call: 1, with: .success([Self.row(title: "Replaced")]))
    await staleReplacement.value
    #expect(await registry.session("gated:one") == nil)
    #expect(await registry.inventories["gated"] == nil)
  }

  private static func row(title: String) -> SessionSummary {
    SessionSummary(
      id: "one",
      title: title,
      agent: "claude",
      source: "gated",
      cwd: "/tmp/project",
      state: .working,
      statusSource: .hook,
      updatedAt: Date()
    )
  }
}

private actor GatedLoadSource: SessionSource {
  nonisolated let id: String
  private var calls = 0
  private var pending: [Int: CheckedContinuation<[SessionSummary], Error>] = [:]
  private var waiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

  init(id: String) {
    self.id = id
  }

  nonisolated func changes() -> AsyncStream<Void> {
    AsyncStream { _ in }
  }

  func discover() async throws -> [SessionSummary] {
    calls += 1
    let call = calls
    return try await withCheckedThrowingContinuation { continuation in
      pending[call] = continuation
      resumeWaiters()
    }
  }

  func waitForDiscoverCall(count: Int) async {
    if calls >= count {
      return
    }
    await withCheckedContinuation { continuation in
      waiters.append((count, continuation))
    }
  }

  func finish(call: Int, with result: Result<[SessionSummary], Error>) {
    guard let continuation = pending.removeValue(forKey: call) else { return }
    continuation.resume(with: result)
  }

  private func resumeWaiters() {
    var remaining: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []
    for waiter in waiters {
      if calls >= waiter.count {
        waiter.continuation.resume()
      } else {
        remaining.append(waiter)
      }
    }
    waiters = remaining
  }

  func transcript(sessionID _: String, limit _: Int) async throws -> [TranscriptEntry] {
    throw SourceError.notSupported
  }

  func screen(sessionID _: String) async throws -> ScreenSnapshot? {
    nil
  }

  func send(text _: String, sessionID _: String) async throws {
    throw SourceError.notSupported
  }

  func send(key _: TerminalKey, sessionID _: String) async throws {
    throw SourceError.notSupported
  }

  func answer(permissionID _: String, decision _: PermissionDecision, sessionID _: String) async throws {
    throw SourceError.notSupported
  }
}
