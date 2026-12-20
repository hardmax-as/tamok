import Foundation
import Synchronization
@testable import TamokClient
import TamokProtocol
import Testing

// The phone's side of the push relay (TAM-147, docs/PUSH-RELAY.md): which registration goes to which host, and the
// three relay calls, against a fake relay. Nothing here touches the network.

nonisolated enum PhoneRelayFixtures {
  static let origin = PushRelayOrigin.production
  static let handle = "dGFtb2stdGVzdC1oYW5kbA"
  static let ownerKey = "bES3krwJlDin1Kai0-Jvm7uUGtCYHmyZiki8hjNawjc"
  static let sendKey = "qF5YL4lGHWN1RbpKf2NJ83_j5JgdGphjhdGAHEdJrBs"
  static let token = String(repeating: "ab", count: 32)
  static let newToken = String(repeating: "cd", count: 32)
  static let created = #"{"handle":"\#(handle)","ownerKey":"\#(ownerKey)","sendKey":"\#(sendKey)"}"#
  static let start = Date(timeIntervalSince1970: 1_800_000_000)

  static func stored(token: String = token, refreshedAt: Date = start, relay: String = origin)
    -> PhoneRelayRegistration
  {
    PhoneRelayRegistration(
      relay: relay, handle: handle, ownerKey: ownerKey, sendKey: sendKey, token: token, environment: .production,
      refreshedAt: refreshedAt
    )
  }

  static let relayRoute = PushRoute(mode: .relay, relay: origin, registered: true)
  static let newRoute = PushRoute(mode: .relay, relay: origin, registered: false)
}

/// Records each request and answers from a queue (default `200 {"ok":true}`).
final nonisolated class FakeRelayHTTP: PushRelayHTTP {
  struct Call {
    var method: String
    var url: String
    var headers: [String: String]
    var body: Data
  }

  struct Answer {
    var status: Int
    var body: String
  }

  private struct State {
    var calls: [Call] = []
    var answers: [Answer] = []
  }

  private let state = Mutex(State())

  var calls: [Call] {
    state.withLock { $0.calls }
  }

  /// Queues the answer to a later request.
  func answer(_ status: Int, _ body: String = "{}") {
    state.withLock { $0.answers.append(Answer(status: status, body: body)) }
  }

  func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
    state.withLock { state in
      state.calls.append(Call(
        method: request.httpMethod ?? "", url: request.url?.absoluteString ?? "",
        headers: request.allHTTPHeaderFields ?? [:], body: request.httpBody ?? Data()
      ))
      let answer = state.answers.isEmpty ? Answer(status: 200, body: #"{"ok":true}"#) : state.answers.removeFirst()
      return (answer.status, Data(answer.body.utf8))
    }
  }
}

@Suite(.timeLimit(.minutes(5)))
struct PushRelayClientTests {
  let clock = PhoneRelayFixtures.start

  @Test func registeringSendsTheTokenUnsignedAndKeepsBothKeys() async throws {
    let http = FakeRelayHTTP()
    http.answer(201, PhoneRelayFixtures.created)
    let client = PushRelayClient(http: http, now: { PhoneRelayFixtures.start })
    let registration = try #require(await client.register(
      relay: PhoneRelayFixtures.origin, token: PhoneRelayFixtures.token, environment: .production
    ))
    #expect(registration == PhoneRelayFixtures.stored())
    #expect(registration.forHost == PushRelayRegistration(
      relay: PhoneRelayFixtures.origin, handle: PhoneRelayFixtures.handle, sendKey: PhoneRelayFixtures.sendKey,
      environment: .production
    ))
    let call = try #require(http.calls.first)
    #expect(call.method == "POST")
    #expect(call.url == "https://tamok-push.hardmax.no/v1/registrations")
    #expect(call.headers[PushRelaySignature.signatureHeader] == nil)
    let body = try JSONSerialization.jsonObject(with: call.body) as? [String: String]
    #expect(body == ["token": PhoneRelayFixtures.token, "environment": "production"])
    // Neither a description nor a dump shows a key or the token.
    let printed = "\(registration) \(String(reflecting: registration))"
    for secret in [PhoneRelayFixtures.ownerKey, PhoneRelayFixtures.sendKey, PhoneRelayFixtures.token] {
      #expect(!printed.contains(secret))
    }
  }

  @Test func aMalformedOrRefusedRegistrationIsNotKept() async {
    for (status, body) in [(201, #"{"handle":"x","ownerKey":"y","sendKey":"z"}"#), (429, "{}"), (201, "<html>")] {
      let http = FakeRelayHTTP()
      http.answer(status, body)
      let created = await PushRelayClient(http: http).register(
        relay: PhoneRelayFixtures.origin, token: PhoneRelayFixtures.token, environment: .sandbox
      )
      #expect(created == nil, "\(status) \(body)")
    }
  }

  @Test func refreshAndUnregisterAreSignedWithTheOwnerKey() async {
    let http = FakeRelayHTTP()
    let client = PushRelayClient(http: http, now: { PhoneRelayFixtures.start })
    let stored = PhoneRelayFixtures.stored()
    #expect(await client.refresh(stored, token: PhoneRelayFixtures.newToken, environment: .production) == .refreshed)
    #expect(await client.unregister(stored))
    let path = "/v1/registrations/\(PhoneRelayFixtures.handle)"
    for (call, method) in zip(http.calls, ["PUT", "DELETE"]) {
      #expect(call.method == method)
      #expect(call.url == PhoneRelayFixtures.origin + path)
      #expect(call.headers[PushRelaySignature.keyHeader] == "owner")
      #expect(call.headers[PushRelaySignature.hostHeader] == nil)
      let request = PushRelaySignature.Request(
        method: method, path: path, body: call.body, time: Int(PhoneRelayFixtures.start.timeIntervalSince1970)
      )
      let expected = PushRelaySignature.headers(for: request, key: PhoneRelayFixtures.ownerKey, scope: .owner)
      #expect(call.headers[PushRelaySignature.signatureHeader] == expected?[PushRelaySignature.signatureHeader])
    }
  }

  @Test func refreshAnswersMeanRefreshedGoneOrFailed() async {
    let cases: [(FakeRelayHTTP.Answer, PushRelayClient.Refresh)] = [
      (.init(status: 200, body: #"{"ok":true}"#), .refreshed),
      (.init(status: 404, body: #"{"error":"unknown-registration"}"#), .gone),
      (.init(status: 401, body: #"{"error":"unauthorized"}"#), .gone),
      (.init(status: 401, body: #"{"error":"clock-skew"}"#), .failed),
      (.init(status: 503, body: #"{"error":"not-configured"}"#), .failed),
    ]
    for (answer, expected) in cases {
      let http = FakeRelayHTTP()
      http.answer(answer.status, answer.body)
      let result = await PushRelayClient(http: http).refresh(
        PhoneRelayFixtures.stored(), token: PhoneRelayFixtures.token, environment: .production
      )
      #expect(result == expected, "\(answer.status) \(answer.body)")
    }
  }
}

@Suite(.timeLimit(.minutes(5)))
struct PushRelayRegistrarTests {
  func registrar(_ http: FakeRelayHTTP, now: Date = PhoneRelayFixtures.start) -> PushRelayRegistrar {
    PushRelayRegistrar(client: PushRelayClient(http: http, now: { now }), now: { now })
  }

  @Test func aRelayHostWithoutARegistrationGetsANewOne() async {
    let http = FakeRelayHTTP()
    http.answer(201, PhoneRelayFixtures.created)
    let resolution = await registrar(http).resolve(
      route: PushRoute(mode: .relay, relay: PhoneRelayFixtures.origin), token: PhoneRelayFixtures.token,
      environment: .production, stored: nil
    )
    #expect(resolution.stored == PhoneRelayFixtures.stored())
    #expect(resolution.forHost == PhoneRelayFixtures.stored().forHost)
    #expect(resolution.changed)
  }

  @Test func anUnchangedRegistrationIsReusedWithoutCallingTheRelay() async {
    let http = FakeRelayHTTP()
    let resolution = await registrar(http, now: PhoneRelayFixtures.start.addingTimeInterval(3600)).resolve(
      route: PhoneRelayFixtures.relayRoute, token: PhoneRelayFixtures.token, environment: .production,
      stored: PhoneRelayFixtures.stored()
    )
    #expect(resolution == .init(
      stored: PhoneRelayFixtures.stored(), forHost: PhoneRelayFixtures.stored().forHost, changed: false
    ))
    #expect(http.calls.isEmpty)
  }

  @Test func aNewTokenAHostWithoutItOrAWeekRefreshes() async {
    struct Case {
      var route: PushRoute
      var token: String
      var now: Date
    }
    let later = PhoneRelayFixtures.start.addingTimeInterval(60)
    let unregistered = PushRoute(mode: .relay, relay: PhoneRelayFixtures.origin, registered: false)
    let cases = [
      Case(route: PhoneRelayFixtures.relayRoute, token: PhoneRelayFixtures.newToken, now: later),
      Case(route: unregistered, token: PhoneRelayFixtures.token, now: later),
      Case(
        route: PhoneRelayFixtures.relayRoute, token: PhoneRelayFixtures.token,
        now: PhoneRelayFixtures.start.addingTimeInterval(8 * 86400)
      ),
    ]
    for testCase in cases {
      let (route, token, now) = (testCase.route, testCase.token, testCase.now)
      let http = FakeRelayHTTP()
      let resolution = await registrar(http, now: now).resolve(
        route: route, token: token, environment: .production, stored: PhoneRelayFixtures.stored()
      )
      #expect(http.calls.map(\.method) == ["PUT"])
      #expect(resolution.stored == PhoneRelayFixtures.stored(token: token, refreshedAt: now))
      #expect(resolution.forHost == PhoneRelayFixtures.stored().forHost)
      #expect(resolution.changed)
    }
  }

  @Test func aRegistrationTheRelayLostIsReplaced() async {
    let http = FakeRelayHTTP()
    http.answer(404, #"{"error":"unknown-registration"}"#)
    let replacement = PhoneRelayFixtures.created
      .replacingOccurrences(of: PhoneRelayFixtures.handle, with: "bmV3LWhhbmRsZS0xMjM0NQ")
    http.answer(201, replacement)
    let resolution = await registrar(http).resolve(
      route: PushRoute(mode: .relay, relay: PhoneRelayFixtures.origin, registered: false),
      token: PhoneRelayFixtures.token, environment: .production, stored: PhoneRelayFixtures.stored()
    )
    #expect(http.calls.map(\.method) == ["PUT", "POST"])
    #expect(resolution.forHost?.handle == "bmV3LWhhbmRsZS0xMjM0NQ")
    #expect(resolution.changed)
  }

  @Test func offlineKeepsTheRegistrationButNeverSendsAStaleToken() async {
    let http = FakeRelayHTTP()
    http.answer(503)
    let sameToken = await registrar(http).resolve(
      route: PushRoute(mode: .relay, relay: PhoneRelayFixtures.origin, registered: false),
      token: PhoneRelayFixtures.token, environment: .production, stored: PhoneRelayFixtures.stored()
    )
    #expect(sameToken == .init(
      stored: PhoneRelayFixtures.stored(), forHost: PhoneRelayFixtures.stored().forHost, changed: false
    ))
    http.answer(503)
    let newToken = await registrar(http).resolve(
      route: PhoneRelayFixtures.relayRoute, token: PhoneRelayFixtures.newToken, environment: .production,
      stored: PhoneRelayFixtures.stored()
    )
    #expect(newToken == .init(stored: PhoneRelayFixtures.stored(), forHost: nil, changed: false))
  }

  @Test func aDirectHostMakesThePhoneDeleteItsRelayRegistration() async {
    let http = FakeRelayHTTP()
    let resolution = await registrar(http).resolve(
      route: .direct, token: PhoneRelayFixtures.token, environment: .production, stored: PhoneRelayFixtures.stored()
    )
    #expect(resolution == .init(stored: nil, forHost: nil, changed: true))
    #expect(http.calls.map(\.method) == ["DELETE"])
    let nothing = await registrar(http).resolve(
      route: .direct, token: PhoneRelayFixtures.token, environment: .production, stored: nil
    )
    #expect(nothing == .init(stored: nil, forHost: nil, changed: false))
    #expect(http.calls.count == 1)
  }

  @Test func aRelayHardmaxDoesNotRunIsNeverContacted() async {
    let http = FakeRelayHTTP()
    for relay in ["https://collect.example", "http://tamok-push.hardmax.no", nil] {
      let resolution = await registrar(http).resolve(
        route: PushRoute(mode: .relay, relay: relay), token: PhoneRelayFixtures.token, environment: .production,
        stored: nil
      )
      #expect(resolution == .init(stored: nil, forHost: nil, changed: false))
    }
    #expect(http.calls.isEmpty)
  }

  @Test func aRegistrationOnTheOtherHardmaxRelayIsMoved() async {
    let http = FakeRelayHTTP()
    http.answer(200)
    http.answer(201, PhoneRelayFixtures.created)
    let resolution = await registrar(http).resolve(
      route: PhoneRelayFixtures.relayRoute, token: PhoneRelayFixtures.token, environment: .production,
      stored: PhoneRelayFixtures.stored(relay: PushRelayOrigin.preview)
    )
    #expect(http.calls.map(\.method) == ["DELETE", "POST"])
    #expect(http.calls.first?.url.hasPrefix(PushRelayOrigin.preview) == true)
    #expect(resolution.stored?.relay == PhoneRelayFixtures.origin)
  }
}
