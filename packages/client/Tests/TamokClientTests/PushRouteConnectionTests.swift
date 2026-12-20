import Foundation
import Synchronization
@testable import TamokClient
import TamokProtocol
import Testing

// A connection learns the host's push route from its first frame and sends the APNs token only to a direct host
// (TAM-147). Fixtures and the fake relay: PushRelayClientTests.swift.

/// Records what the connection asked the app for, and answers with a registration (or nil).
final nonisolated class RouteRecorder: Sendable {
  private let calls = Mutex<[(PushRoute, String)]>([])
  private let answer: PushRelayRegistration?

  init(answer: PushRelayRegistration?) {
    self.answer = answer
  }

  var routes: [PushRoute] {
    calls.withLock { $0.map(\.0) }
  }

  var tokens: [String] {
    calls.withLock { $0.map(\.1) }
  }

  var handler: PushRouteHandler {
    { route, token, _ in
      self.calls.withLock { $0.append((route, token)) }
      return self.answer
    }
  }
}

@Suite(.timeLimit(.minutes(5)))
struct HostConnectionPushRouteTests {
  static let registration = PhoneRelayFixtures.stored().forHost

  func connection(_ factory: FakeHostFactory, store: HostStore, recorder: RouteRecorder) -> HostConnection {
    HostConnection(
      store: store, deviceId: "device-1", configuration: Fixtures.fast, onPushRoute: recorder.handler
    ) { factory.make() }
  }

  static func relayHost() -> FakeHostFactory {
    FakeHostFactory { _ in
      (nil, { frame in
        switch frame {
        case .hello: [.pushRoute(PhoneRelayFixtures.newRoute), .snapshot(seq: 1, sessions: [])]
        case let .ping(nonce): [.pong(nonce: nonce)]
        default: []
        }
      })
    }
  }

  static func isToken(_ frame: ClientFrame) -> Bool {
    if case .liveActivityToken = frame {
      return true
    }
    if case .registerPushToken = frame {
      return true
    }
    return false
  }

  @Test func aRelayHostGetsTheRegistrationAndNeverTheToken() async {
    let factory = Self.relayHost()
    let store = HostStore()
    let recorder = RouteRecorder(answer: Self.registration)
    let connection = connection(factory, store: store, recorder: recorder)
    await connection.setPushToken(PhoneRelayFixtures.token, environment: .production)
    await connection.start()
    #expect(await eventually { await factory.all.first?.sent.contains(.registerPushRelay(Self.registration)) == true })
    #expect(recorder.routes == [PhoneRelayFixtures.newRoute])

    await connection.setActivityToken("activity", environment: .sandbox, active: true)
    // A new APNs token refreshes the registration through the app, and still never reaches the host.
    await connection.setPushToken(PhoneRelayFixtures.newToken, environment: .production)
    #expect(await eventually { recorder.tokens == [PhoneRelayFixtures.token, PhoneRelayFixtures.newToken] })
    #expect(await eventually {
      await factory.all[0].sent.count { $0 == .registerPushRelay(Self.registration) } == 2
    })
    #expect(await !factory.all[0].sent.contains(where: Self.isToken))
    await connection.stop()
  }

  @Test func withoutARegistrationARelayHostGetsNothing() async {
    let factory = Self.relayHost()
    let store = HostStore()
    let recorder = RouteRecorder(answer: nil)
    let connection = connection(factory, store: store, recorder: recorder)
    await connection.setPushToken(PhoneRelayFixtures.token, environment: .production)
    await connection.start()
    #expect(await eventually { recorder.routes.count == 1 })
    #expect(await !factory.all[0].sent.contains {
      if case .registerPushRelay = $0 {
        return true
      }
      return Self.isToken($0)
    })
    await connection.stop()
  }

  @Test func aDirectHostGetsTheTokenAndTheAppHearsTheDirectRoute() async {
    let factory = FakeHostFactory { _, _ in .snapshot(seq: 1, sessions: []) }
    let store = HostStore()
    let recorder = RouteRecorder(answer: Self.registration)
    let connection = connection(factory, store: store, recorder: recorder)
    await connection.setPushToken(PhoneRelayFixtures.token, environment: .production)
    await connection.start()
    let token = ClientFrame.registerPushToken(token: PhoneRelayFixtures.token, environment: .production)
    #expect(await eventually { await factory.all.first?.sent.contains(token) == true })
    #expect(await eventually { recorder.routes == [.direct] })
    #expect(await !factory.all[0].sent.contains(.registerPushRelay(Self.registration)))
    await connection.stop()
  }

  @Test func noTokenGoesOutBeforeTheHostsFirstFrame() async {
    let factory = FakeHostFactory { _ in (nil, { _ in [] }) }
    let store = HostStore()
    let connection = connection(factory, store: store, recorder: RouteRecorder(answer: nil))
    await connection.setPushToken(PhoneRelayFixtures.token, environment: .production)
    await connection.start()
    #expect(await eventually { factory.all.first != nil })
    try? await Task.sleep(for: .milliseconds(50))
    #expect(await !(factory.all[0].sent.contains(where: Self.isToken)))
    await factory.all[0].deliver(.snapshot(seq: 1, sessions: []))
    #expect(await eventually { await factory.all[0].sent.contains(where: Self.isToken) })
    await connection.stop()
  }
}
