import Foundation
import Network
@testable import TamokClient
import Testing

/// Verifies `WebSocketTransport.mapError` preserves abnormal close codes and platform/POSIX transport errors
/// instead of collapsing them to `.closed`, while keeping explicit cancellations and auth failures intact.
@Suite(.timeLimit(.minutes(5)))
struct WebSocketTransportErrorTests {
  @Test func preservesUnauthorizedAndExplicitClose() {
    let posixReset = NSError(domain: NSPOSIXErrorDomain, code: Int(ECONNRESET))
    #expect(WebSocketTransport.mapError(
      posixReset, httpStatus: 401, closeCode: .invalid, closeReason: nil, closedByClient: false
    ) == .unauthorized)
    #expect(WebSocketTransport.mapError(
      posixReset, httpStatus: 403, closeCode: .invalid, closeReason: nil, closedByClient: false
    ) == .unauthorized)
    #expect(WebSocketTransport.mapError(
      posixReset, httpStatus: nil, closeCode: .policyViolation, closeReason: nil, closedByClient: true
    ) == .closed)
    #expect(WebSocketTransport.mapError(
      URLError(.cancelled), httpStatus: nil, closeCode: .invalid, closeReason: nil, closedByClient: false
    ) == .closed)
    #expect(WebSocketTransport.mapError(
      posixReset, httpStatus: nil, closeCode: .normalClosure, closeReason: nil, closedByClient: false
    ) == .closed)
    #expect(WebSocketTransport.mapError(
      posixReset, httpStatus: nil, closeCode: .goingAway, closeReason: nil, closedByClient: false
    ) == .closed)
  }

  @Test func preservesAbnormalServerCloseCodeAndSanitizesReason() {
    let generic = NSError(domain: NSPOSIXErrorDomain, code: Int(ENOTCONN))
    let withReason = WebSocketTransport.mapError(
      generic,
      httpStatus: nil,
      closeCode: .messageTooBig,
      closeReason: Data("frame\ttoo\nbig\u{0007}!".utf8),
      closedByClient: false
    )
    #expect(withReason == .transport("closed (1009: frame too big !)"))

    let longReason = Data(String(repeating: "a", count: 120).utf8)
    let capped = WebSocketTransport.mapError(
      generic, httpStatus: nil, closeCode: .policyViolation, closeReason: longReason, closedByClient: false
    )
    #expect(capped == .transport("closed (1008: \(String(repeating: "a", count: 60)))"))

    let withoutReason = WebSocketTransport.mapError(
      generic, httpStatus: nil, closeCode: .internalServerError, closeReason: nil, closedByClient: false
    )
    #expect(withoutReason == .transport("closed (1011)"))
  }

  @Test func mapsPOSIXCFNetworkNWAndURLErrorsToTransport() {
    let cases: [(any Error, ConnectionError)] = [
      (URLError(.timedOut), .transport("timed out")),
      (NSError(domain: NSPOSIXErrorDomain, code: Int(ECONNRESET)), .transport("connection reset")),
      (NSError(domain: NSPOSIXErrorDomain, code: Int(ETIMEDOUT)), .transport("timed out")),
      (NSError(domain: NSPOSIXErrorDomain, code: Int(EPIPE)), .transport("broken pipe")),
      (NSError(domain: NSPOSIXErrorDomain, code: Int(ENOTCONN)), .transport("socket not connected")),
      (NSError(domain: "kCFErrorDomainCFNetwork", code: -1005), .transport("network error -1005")),
      (NWError.posix(.ECONNRESET), .transport("connection reset")),
    ]
    for (error, expected) in cases {
      let actual = WebSocketTransport.mapError(
        error, httpStatus: nil, closeCode: .invalid, closeReason: nil, closedByClient: false
      )
      #expect(actual == expected)
    }
  }

  @Test func foregroundProbeReconnectsWhenPingFailsDuringInFlightUpload() async throws {
    let factory = FakeHostFactory { _ in
      (nil, { frame in
        switch frame {
        case .hello: [.snapshot(seq: 1, sessions: [])]
        case let .ping(nonce): [.pong(nonce: nonce)]
        default: []
        }
      })
    }
    let store = HostStore()
    let connection = HostConnection(store: store, deviceId: "dev", configuration: Fixtures.fast) { factory.make() }
    await connection.start()
    try #require(await connection.waitUntilLive(timeout: .seconds(2)))
    defer { Task { await connection.stop() } }

    let first = try #require(factory.all.first)
    let pending = Task { try? await connection.sendText("hold", sessionId: "s1") }
    try #require(await eventually { store.pendingWrites.count == 1 })
    await first.refuseSends()

    await connection.ensureConnectedAfterForeground(fromBackground: true)
    #expect(await eventually { factory.all.count == 2 && store.connection == .live })
    _ = await pending.value
  }
}
