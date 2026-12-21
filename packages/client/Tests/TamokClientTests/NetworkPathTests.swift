import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct NetworkPathTests {
  private let wifi = HostNetworkPath.Route.available(interfaces: ["en0", "utun3"], gateways: [])
  private let cell = HostNetworkPath.Route.available(interfaces: ["pdp_ip0", "utun3"], gateways: [])
  private let noTunnel = HostNetworkPath.Route.available(interfaces: ["en0"], gateways: [])

  private struct Fixture {
    let monitor = AsyncStream<HostNetworkPath>.makeStream()
    let factory = FakeHostFactory { _, _ in .snapshot(seq: 7, sessions: []) }
    let store = HostStore()
    let connection: HostConnection

    init() {
      let stream = monitor.stream
      connection = HostConnection(
        store: store, deviceId: "phone", configuration: Fixtures.fast, pathUpdates: { stream },
        makeTransport: factory.make
      )
    }

    func sample(_ route: HostNetworkPath.Route, _ quality: HostLinkQuality) {
      monitor.continuation.yield(HostNetworkPath(route: route, quality: quality))
    }
  }

  @Test func healthyRouteAndQualityChangesKeepTheLiveSocket() async throws {
    let f = Fixture()
    await f.connection.start()
    f.sample(wifi, .good)
    try #require(await eventually { f.store.connection == .live && f.store.linkQuality == .good })
    f.sample(wifi, .poor)
    try #require(await eventually { f.store.linkQuality == .poor })
    f.sample(wifi, .poor)
    try await Task.sleep(for: .milliseconds(500))
    #expect(f.factory.all.count == 1)
    await f.connection.stop()
  }

  @Test func flappingSettlesOnOneNewRouteAndResumesFromTheLastSequence() async throws {
    let f = Fixture()
    await f.connection.start()
    f.sample(wifi, .good)
    try #require(await eventually { f.store.lastSeq == 7 && f.store.linkQuality == .good })
    f.sample(noTunnel, .moderate)
    try #require(await eventually { f.store.linkQuality == .moderate })
    f.sample(wifi, .good)
    try #require(await eventually { f.store.linkQuality == .good })
    f.sample(cell, .moderate)
    try #require(await eventually { f.factory.all.count == 2 && f.store.connection == .live })
    let second = f.factory.all[1]
    #expect(await f.factory.all[0].closed)
    #expect(await second.sent.contains(.hello(expectedPhoneHello(lastSeq: 7))))
    f.sample(cell, .good)
    try await Task.sleep(for: .milliseconds(500))
    #expect(f.factory.all.count == 2)
    await f.connection.stop()
  }

  @Test func foregroundReconnectDuringTunnelChangeReplacesTheSocketOnlyOnce() async throws {
    let f = Fixture()
    await f.connection.start()
    f.sample(wifi, .good)
    try #require(await eventually { f.store.linkQuality == .good && f.store.connection == .live })
    f.sample(noTunnel, .moderate)
    try #require(await eventually { f.store.linkQuality == .moderate })
    await f.connection.reconnectNow()
    try #require(await eventually { f.factory.all.count == 2 && f.store.connection == .live })
    try await Task.sleep(for: .milliseconds(500))
    #expect(f.factory.all.count == 2)
    await f.connection.stop()
  }

  @Test func routeChangesLetASlowReplacementFinish() async throws {
    let monitor = AsyncStream<HostNetworkPath>.makeStream()
    let factory = FakeHostFactory { index in
      (nil, { frame in
        if index == 0, case .hello = frame {
          return [.snapshot(seq: 7, sessions: [])]
        }
        return []
      })
    }
    let store = HostStore()
    let connection = HostConnection(
      store: store,
      deviceId: "phone",
      pathUpdates: { monitor.stream },
      makeTransport: factory.make
    )
    monitor.continuation.yield(HostNetworkPath(route: wifi, quality: .good))
    await connection.start()
    try #require(await eventually { store.lastSeq == 7 && store.linkQuality == .good })
    monitor.continuation.yield(HostNetworkPath(route: cell, quality: .moderate))
    try #require(await eventually { factory.all.count == 2 })
    let replacement = factory.all[1]
    for route in [wifi, cell, wifi] {
      monitor.continuation.yield(HostNetworkPath(route: route, quality: .moderate))
      try await Task.sleep(for: .milliseconds(500))
    }
    await replacement.deliver(.snapshot(seq: 8, sessions: []))
    #expect(await eventually { store.lastSeq == 8 && store.connection == .live })
    #expect(factory.all.count == 2)
    await connection.stop()
  }

  @Test func aSilentReplacementRetriesWithoutAnotherRouteChange() async throws {
    let monitor = AsyncStream<HostNetworkPath>.makeStream()
    let factory = FakeHostFactory { index in
      (nil, { frame in
        if index != 1, case .hello = frame {
          return [.snapshot(seq: UInt64(index + 1), sessions: [])]
        }
        return []
      })
    }
    let store = HostStore()
    let connection = HostConnection(
      store: store,
      deviceId: "phone",
      configuration: .init(staleAfter: .seconds(1)),
      pathUpdates: { monitor.stream },
      makeTransport: factory.make
    )
    monitor.continuation.yield(HostNetworkPath(route: wifi, quality: .good))
    await connection.start()
    try #require(await eventually { store.lastSeq == 1 && store.linkQuality == .good })
    monitor.continuation.yield(HostNetworkPath(route: cell, quality: .moderate))
    try #require(await eventually { factory.all.count == 2 })
    let replacement = factory.all[1]
    try #require(await eventually { await replacement.sent.contains(.hello(expectedPhoneHello(lastSeq: 1))) })
    // This route stays stable. Nothing except the silent socket's own timer can wake recovery.
    #expect(await eventually(timeout: .seconds(8)) { store.lastSeq == 3 && store.connection == .live })
    #expect(factory.all.count == 3)
    await connection.stop()
  }

  @Test func aRequestedSnapshotSurvivesAHandoffUntilApplied() async throws {
    let monitor = AsyncStream<HostNetworkPath>.makeStream()
    let factory = FakeHostFactory { index, _ in index == 0 ? .snapshot(seq: 7, sessions: []) : nil }
    let store = HostStore()
    let connection = HostConnection(
      store: store,
      deviceId: "phone",
      pathUpdates: { monitor.stream },
      makeTransport: factory.make
    )
    monitor.continuation.yield(HostNetworkPath(route: wifi, quality: .good))
    await connection.start()
    try #require(await eventually { store.lastSeq == 7 && store.linkQuality == .good })
    let full = ClientFrame.hello(expectedPhoneHello(lastSeq: nil))
    await connection.reconnectNow(forceSnapshot: true)
    try #require(await eventually { await factory.all.last?.sent.contains(full) == true && factory.all.count == 2 })
    monitor.continuation.yield(HostNetworkPath(route: cell, quality: .moderate))
    // The second socket's first frame (its pong) may arrive before or after this route change. Either way it was
    // opened on Wi-Fi, so the change hands off.
    try #require(await eventually { factory.all.count == 3 })
    let replacement = factory.all[2]
    #expect(await eventually { await replacement.sent.contains(full) })
    await replacement.deliver(.snapshot(seq: 8, sessions: []))
    try #require(await eventually { store.lastSeq == 8 })
    await connection.reconnectNow()
    #expect(await eventually {
      await factory.all.last?.sent.contains(.hello(expectedPhoneHello(lastSeq: 8))) == true
    })
    await connection.stop()
  }

  @Test func quickRefusalsCannotResetBackoffOnEveryRouteChange() async throws {
    let monitor = AsyncStream<HostNetworkPath>.makeStream()
    let factory = FakeHostFactory { _ in (.transport("Connection refused"), { _ in [] }) }
    let store = HostStore()
    let connection = HostConnection(
      store: store, deviceId: "phone",
      configuration: .init(backoffBase: .seconds(30), jitter: false),
      pathUpdates: { monitor.stream }, makeTransport: factory.make
    )
    monitor.continuation.yield(HostNetworkPath(route: wifi, quality: .good))
    await connection.start()
    try #require(await eventually {
      if case .reconnecting(_, 1) = store.connection {
        return store.linkQuality == .good
      }
      return false
    })
    monitor.continuation.yield(HostNetworkPath(route: cell, quality: .moderate))
    try #require(await eventually {
      if case .reconnecting(_, 2) = store.connection {
        return true
      }
      return false
    })
    for route in [wifi, cell, wifi] {
      monitor.continuation.yield(HostNetworkPath(route: route, quality: .moderate))
      try await Task.sleep(for: .milliseconds(500))
    }
    #expect(factory.all.count == 2)
    await connection.stop()
  }

  @Test func aNewRouteInterruptsBackoff() async throws {
    let monitor = AsyncStream<HostNetworkPath>.makeStream()
    let factory = FakeHostFactory { index in
      (index == 0 ? .transport("Unavailable") : nil, { frame in
        if case .hello = frame {
          return [.snapshot(seq: 9, sessions: [])]
        }
        return []
      })
    }
    let store = HostStore()
    let connection = HostConnection(
      store: store, deviceId: "phone", configuration: .init(backoffBase: .seconds(30)),
      pathUpdates: { monitor.stream }, makeTransport: factory.make
    )
    monitor.continuation.yield(HostNetworkPath(route: wifi, quality: .good))
    await connection.start()
    try #require(await eventually {
      if case .reconnecting = store.connection {
        return store.linkQuality == .good
      }
      return false
    })
    monitor.continuation.yield(HostNetworkPath(route: cell, quality: .moderate))
    #expect(await eventually { store.connection == .live && store.lastSeq == 9 })
    #expect(factory.all.count == 2)
    await connection.stop()
  }

  @Test func losingThePathPausesRetriesAndStopCancelsPendingHandoffs() async throws {
    let f = Fixture()
    await f.connection.start()
    f.sample(wifi, .good)
    try #require(await eventually { f.store.linkQuality == .good && f.store.connection == .live })
    f.sample(.unavailable, .unknown)
    try #require(await eventually {
      if case .offline = f.store.connection {
        return true
      }
      return false
    })
    await f.connection.reconnectNow()
    #expect(f.factory.all.count == 1)
    f.sample(noTunnel, .good)
    try #require(await eventually { f.factory.all.count == 2 && f.store.connection == .live })
    f.sample(wifi, .poor)
    try #require(await eventually { f.store.linkQuality == .poor })
    await f.connection.stop()
    try await Task.sleep(for: .milliseconds(500))
    #expect(f.store.connection == .idle && f.store.linkQuality == .unknown)
    #expect(f.factory.all.count == 2)
  }
}

extension NetworkPathTests {
  @Test func aReplyOnTheOldRouteDuringTheDebounceStillHandsOff() async throws {
    let monitor = AsyncStream<HostNetworkPath>.makeStream()
    // The first socket answers nothing on its own, not even the handshake ping.
    let factory = FakeHostFactory { index in
      (nil, { frame in
        guard index > 0 else { return [] }
        switch frame {
        case .hello: return [.snapshot(seq: 8, sessions: [])]
        case let .ping(nonce): return [.pong(nonce: nonce)]
        default: return []
        }
      })
    }
    let store = HostStore()
    let connection = HostConnection(
      store: store, deviceId: "phone", pathUpdates: { monitor.stream }, makeTransport: factory.make
    )
    monitor.continuation.yield(HostNetworkPath(route: wifi, quality: .good))
    await connection.start()
    let hello = ClientFrame.hello(expectedPhoneHello(lastSeq: nil))
    try #require(await eventually {
      await factory.all.first?.sent.contains(hello) == true && store.linkQuality == .good
    })
    let first = factory.all[0]
    monitor.continuation.yield(HostNetworkPath(route: cell, quality: .moderate))
    try #require(await eventually { store.linkQuality == .moderate })
    // The route change now waits out its 350 ms debounce, and the socket opened on Wi-Fi answers meanwhile.
    await first.deliver(.snapshot(seq: 7, sessions: []))
    #expect(await eventually { factory.all.count == 2 && store.lastSeq == 8 })
    #expect(await first.closed)
    await connection.stop()
  }
}

private func expectedPhoneHello(lastSeq: UInt64?) -> Hello {
  var hello = Hello(deviceId: "phone", lastSeq: lastSeq)
  hello.agentSearchVersion = 1
  return hello
}
