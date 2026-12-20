#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import Hummingbird
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct OpenCodeServiceTests {
  private let secret = "testOnlySentinel"
  private var auth: String {
    "Basic " + Data(("opencode:" + secret).utf8).base64EncodedString()
  }

  /// Exercise the production HTTP client and routing against an authenticated disposable listener.
  @Test func loopbackServicePublishesItsSessionAndRefusesRedirects() async throws {
    let router = Router()
    let followed = LockedValue(false)
    let authorizedHits = LockedValue(0)
    let reportedPID = LockedValue(getppid())
    installRoutes(router, pid: reportedPID, hits: authorizedHits, followed: followed)
    let (ports, bound) = AsyncStream.makeStream(of: Int.self)
    let app = Application(
      router: router, configuration: .init(address: .hostname("127.0.0.1", port: 0)),
      onServerRunning: { channel in
        if let port = channel.localAddress?.port {
          bound.yield(port)
        }
        bound.finish()
      }
    )
    let server = Task { try await app.run() }
    defer { server.cancel() }
    var iterator = ports.makeAsyncIterator()
    let port = try #require(await iterator.next())
    let service = try #require(OpenCodeService(.init(
      url: "http://127.0.0.1:\(port)", password: secret, version: "2.4.1", pid: getpid()
    )))
    let stale = try #require(OpenCodeService(.init(
      url: service.base.absoluteString, password: secret, version: "2.4.1", pid: getppid()
    )))
    #expect(await !stale.isAvailable())
    #expect(authorizedHits.value == 0)
    reportedPID.value = getpid()
    #expect(await service.isAvailable())
    #expect(authorizedHits.value == 1)
    await #expect(throws: URLError.self) { _ = try await stale.read("/api/info") }
    #expect(authorizedHits.value == 1)
    try await assertRedactedFrames(service, secret: secret, auth: auth)
    await #expect(throws: URLError.self) { _ = try await service.read("/api/redirect") }
    #expect(!followed.value)
  }

  private func assertRedactedFrames(_ service: OpenCodeService, secret: String, auth: String) async throws {
    let registry = SessionRegistry()
    await registry.register(OpenCodeSource(service: { service }))
    await registry.refreshAll()
    let session = try #require(await registry.session("opencode:ses_example"))
    #expect(session.state == .needsYou(reason: .permission))
    #expect(session.capabilities == [
      .readTranscript, .readTranscriptPages, .sendText, .sendKeys, .answerPermission, .park,
    ])
    #expect(session.pendingPermission?.id == "per_example")
    #expect(session.pendingPermission?.tool == "inspect")
    #expect(session.pendingPermission?.detail == "sample.txt")
    #expect(session.pendingPermission?.evidenceComplete == true)
    #expect(session.title == "Title [redacted]" && session.model?.name == "local/[redacted]")
    let entries = try await registry.transcript(sessionID: session.id, limit: 10)
    #expect(entries.map(\.text) == ["[redacted] [redacted] [redacted]"])
    let frames: [ServerFrame] = [
      .snapshot(seq: 1, sessions: [session]),
      .transcript(sessionId: session.id, entries: entries, replace: true),
    ]
    for frame in frames {
      let wire = try #require(String(bytes: WireCoding.wireEncoder().encode(frame), encoding: .utf8))
      #expect(!wire.contains(secret) && !wire.contains(String(auth.dropFirst(6))))
    }
  }

  private func installRoutes(
    _ router: Router<BasicRequestContext>, pid: LockedValue<Int32>,
    hits: LockedValue<Int>,
    followed: LockedValue<Bool>
  ) {
    router.get("/api/info") { request, _ -> Response in
      guard request.headers[.authorization] == auth else { return Response(status: .unauthorized) }
      hits.value += 1
      return Self.json(Data("{\"pid\":\(pid.value),\"version\":\"2.4.1\"}".utf8))
    }
    router.get("/api/session") { _, _ in try Self.json(Data(Fixture.text("real/opencode/session.json")
        .replacingOccurrences(of: "Fixture session", with: "Title " + secret)
        .replacingOccurrences(of: "\"fixture\"", with: "\"" + auth + "\"").utf8)) }
    router.get("/api/session/ses_example/message") { _, _ in
      let encoded = Data(("opencode:" + secret).utf8).base64EncodedString()
      let rows: [[String: Any]] = [
        ["id": "msg_sample", "type": "user", "text": secret + " " + auth + " " + encoded, "time": ["created": 0]],
        ["id": "msg_" + secret, "type": "user", "text": "skip this identifier", "time": ["created": 0]],
      ]
      return try Self.json(JSONSerialization.data(withJSONObject: ["data": rows]))
    }
    router.get("/api/permission/request") { _, _ in try Self.json(Fixture.data("real/opencode/permission.json")) }
    router
      .get("/api/form") { _, _ in Self.json(Data(#"{"location":{"directory":"/example/project"},"data":[]}"#.utf8)) }
    router.get("/api/redirect") { _, _ in Response(status: .found, headers: [.location: "/api/private"]) }
    router.get("/api/private") { _, _ in
      followed.value = true
      return Self.json(Data("{}".utf8))
    }
  }

  private static func json(_ data: Data) -> Response {
    Response(status: .ok, headers: [.contentType: "application/json"], body: .init(byteBuffer: .init(bytes: data)))
  }
}
