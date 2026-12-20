#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
@testable import TamokHost
import Testing
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Suite(.timeLimit(.minutes(5)))
struct HookForwarderTests {
  @Test func installedCommandUsesOnlyApprovedMetadataAndEndpoint() throws {
    let body = Data("{}".utf8)
    let request = try #require(HookForwarder.request(
      agent: "claude",
      arguments: ["PermissionRequest", "--socket", "/fixture/h"],
      stdin: body,
      environment: ["ZMX_SESSION": "one", "HOME": "/fixture"]
    ))
    #expect(request.path == "/hooks/claude/permission-request" && request.timeout > 100)
    #expect(request.headers["X-Tamok-Zmx-Session"] == "one" && request.headers["HOME"] == nil)
    for args in [["Stop", "--port", "41921"], ["Other", "--socket", "/fixture/h"], ["Stop", "--socket", "relative"]] {
      #expect(HookForwarder.request(agent: "codex", arguments: args, stdin: body, environment: [:]) == nil)
    }
    #expect(HookForwarder.request(
      agent: "claude",
      arguments: ["Stop", "--socket", "/fixture/h"],
      stdin: Data(count: HookLimits.maxBodyBytes + 1),
      environment: [:]
    ) == nil)
  }

  @Test func onlyOneListenerCanReserveAHostDirectory() throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let address = temp.url.appending(path: "hooks/fixture")
    let first = try HookSocket.reserve(address)
    #expect(throws: UnixSocketClient.Failure.unavailable) { try HookSocket.reserve(address) }
    try first.close()
    try HookSocket.reserve(address).close()
  }

  @Test func anUnverifiedPeerReceivesZeroBytes() throws {
    var fds: [Int32] = [-1, -1]
    try #require(socketpair(AF_UNIX, PlatformSocket.stream, 0, &fds) == 0)
    defer { close(fds[0]); close(fds[1]) }
    #expect(throws: UnixSocketClient.Failure.unavailable) {
      try HookSocket.exchange(
        fds[0],
        path: "/hooks/claude/permission-request",
        headers: [:],
        body: Data("fixture".utf8),
        verify: { _ in false }
      )
    }
    var byte: UInt8 = 0
    #expect(recv(fds[1], &byte, 1, Int32(MSG_DONTWAIT)) == -1 && errno == EAGAIN)
  }

  @Test func aSilentHostIsATimeoutNotAMalformedReply() throws {
    var fds: [Int32] = [-1, -1]
    try #require(socketpair(AF_UNIX, PlatformSocket.stream, 0, &fds) == 0)
    defer { close(fds[0]); close(fds[1]) }
    var time = timeval(tv_sec: 0, tv_usec: 200_000)
    try #require(setsockopt(fds[0], SOL_SOCKET, SO_RCVTIMEO, &time, socklen_t(MemoryLayout<timeval>.size)) == 0)
    #expect(throws: UnixSocketClient.Failure.timedOut) {
      try HookSocket.exchange(
        fds[0], path: "/hooks/claude/event", headers: [:], body: Data("{}".utf8), verify: { _ in true }
      )
    }
  }

  /// TAM-159: a host that sends a whole reply but keeps the connection open. The client ends its request with a
  /// half-close and returns the reply at once instead of waiting for EOF until the timeout.
  @Test func aCompleteReplyReturnsWithoutWaitingForTheHostToClose() throws {
    let replies = [
      ("HTTP/1.1 200 OK\r\nContent-Length: 11\r\n\r\n{\"ok\":true}", 200),
      ("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n", 200),
      ("HTTP/1.1 204 No Content\r\n\r\n", 204),
    ]
    for (raw, status) in replies {
      var fds: [Int32] = [-1, -1]
      try #require(socketpair(AF_UNIX, PlatformSocket.stream, 0, &fds) == 0)
      defer { close(fds[0]); close(fds[1]) }
      // Bounded on both ends, so a regression fails instead of hanging.
      var time = timeval(tv_sec: 5, tv_usec: 0)
      for fd in fds {
        try #require(setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &time, socklen_t(MemoryLayout<timeval>.size)) == 0)
      }
      let response = Array(raw.utf8)
      try #require(write(fds[1], response, response.count) == response.count)
      let start = ContinuousClock.now
      let reply = try HookSocket.exchange(
        fds[0], path: "/hooks/claude/event", headers: [:], body: Data("{}".utf8), verify: { _ in true }
      )
      #expect(ContinuousClock.now - start < .seconds(1), "waited for EOF after a complete \(status) reply")
      let body = raw.components(separatedBy: "\r\n\r\n").last ?? ""
      #expect(reply.status == status && reply.body == Data(body.utf8))
      // The host sees the whole request, then end of input.
      var request = Data()
      var chunk = [UInt8](repeating: 0, count: 4096)
      var count = read(fds[1], &chunk, chunk.count)
      while count > 0 {
        request.append(contentsOf: chunk.prefix(count))
        count = read(fds[1], &chunk, chunk.count)
      }
      #expect(count == 0 && String(bytes: request, encoding: .utf8)?.hasSuffix("\r\n\r\n{}") == true)
    }
  }

  @Test func legacyHTTPRouteCannotHoldOrAnswerAPrompt() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let url = host.base.appending(path: "hooks/claude/permission-request")
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.httpBody = try hookFixture("permission-request-bash")
    let (_, response) = try await URLSession.shared.data(for: request)
    #expect((response as? HTTPURLResponse)?.statusCode == 404)
    #expect(await host.runtime.broker.held.isEmpty)
  }

  @Test func missingHostReturnsNoDecision() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let request = try #require(HookForwarder.request(
      agent: "claude",
      arguments: [
        "PermissionRequest",
        "--socket",
        HookSocket.address(directory: directory).path,
      ],
      stdin: Data("{}".utf8),
      environment: [:]
    ))
    #expect(await HookForwarder.forward(request).isEmpty)
  }
}
