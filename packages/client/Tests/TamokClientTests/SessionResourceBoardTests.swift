import Foundation
import Observation
import Synchronization
@testable import TamokClient
import TamokProtocol
import Testing

/// CPU and memory per session (TAM-137) in the client store.
@Suite(.timeLimit(.minutes(5)))
struct SessionResourceBoardTests {
  private static let busy = SessionResourceUsage(cpuPercent: 187.4, memoryBytes: 1 << 30, processes: 14, unreadable: 1)

  private static func sample(_ sessions: [String: SessionResourceUsage]) -> ServerFrame {
    .sessionResources(SessionResources(asOf: Date(), sessions: sessions))
  }

  @Test func aSampleFillsEntriesAndTheNextClearsWhatItLeavesOut() {
    let store = HostStore()
    store.apply(Self.sample(["a": Self.busy, "b": Self.busy]))
    #expect(store.resources.entry(for: "a").usage == Self.busy)
    store.apply(Self.sample(["a": Self.busy]))
    #expect(store.resources.entry(for: "b").usage == nil)
    // Figures from a connection that ended are no longer current.
    store.setConnection(.idle)
    #expect(store.resources.entry(for: "a").usage == nil)
  }

  @Test func hostFiguresAreSanitized() {
    let store = HostStore()
    let long = String(repeating: "x", count: SessionResourceBoard.maxIDBytes + 1)
    store.apply(Self.sample([
      "nan": SessionResourceUsage(cpuPercent: .nan, memoryBytes: 1, processes: -3, unreadable: 9),
      "negative": SessionResourceUsage(cpuPercent: -5, memoryBytes: 1, processes: 2, unreadable: 1),
      long: Self.busy,
    ]))
    #expect(store.resources.entry(for: "nan").usage == SessionResourceUsage(
      cpuPercent: nil, memoryBytes: 1, processes: 0, unreadable: 0
    ))
    #expect(store.resources.entry(for: "negative").usage?.cpuPercent == nil)
    #expect(store.resources.entry(for: long).usage == nil)
  }

  /// A view that reads one session's figures redraws for that session only, and views that read the session list
  /// never redraw for a sample.
  @Test func aSampleInvalidatesOnlyTheEntryThatChanged() {
    let store = HostStore()
    let first = store.resources.entry(for: "a")
    let second = store.resources.entry(for: "b")
    store.apply(Self.sample(["b": Self.busy]))
    // Every frame moves `lastUpdated`, so only the session list and side values are read here.
    let list = Invalidation { _ = store.sessions; _ = store.hostStatus }
    let readsFirst = Invalidation { _ = first.usage }
    let readsSecond = Invalidation { _ = second.usage }
    store.apply(Self.sample(["a": Self.busy, "b": Self.busy]))
    #expect(readsFirst.fired)
    #expect(!readsSecond.fired, "an unchanged session redraws")
    #expect(!list.fired, "a sample redraws the session list")
  }
}

extension HostConnectionTests {
  @Test(arguments: [false, true])
  func resourcesAreAskedForOnlyWhenConfigured(wanted: Bool) async throws {
    let factory = FakeHostFactory { _, _ in .snapshot(seq: 1, sessions: []) }
    var configuration = Fixtures.fast
    configuration.wantsResources = wanted
    let store = HostStore()
    let connection = HostConnection(store: store, deviceId: "paired", configuration: configuration) { factory.make() }
    await connection.start()
    try #require(await eventually { store.connection == .live })
    let transport = try #require(factory.all.first)
    let hello = try #require(await hellos(transport).first)
    #expect(hello.wantsResources == (wanted ? true : nil))
    await connection.stop()
  }
}

/// Records whether anything read in `read` changed afterwards.
private final nonisolated class Invalidation: Sendable {
  private let changed = Mutex(false)

  var fired: Bool {
    changed.withLock { $0 }
  }

  init(_ read: () -> Void) {
    withObservationTracking(read) { [self] in
      changed.withLock { $0 = true }
    }
  }
}
