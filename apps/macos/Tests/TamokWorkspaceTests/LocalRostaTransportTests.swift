import Darwin
import Foundation
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(2)))
struct LocalRostaTransportTests {
  private struct PeerTranscript: Sendable {
    let claim: [UInt8]?
    let input: [UInt8]?
    let resize: [UInt8]?
  }

  private struct MockSocketServer {
    let dir: URL
    let path: String
    let listenFD: Int32

    init() throws {
      dir = URL(fileURLWithPath: "/tmp", isDirectory: true)
        .appending(path: "tmkr-" + UUID().uuidString.prefix(8), directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      path = dir.appending(path: "keeper.v1").path
      listenFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
      try #require(listenFD >= 0)
      var addr = sockaddr_un()
      addr.sun_family = sa_family_t(AF_UNIX)
      addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
      withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: path.utf8) }
      let bound = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          Darwin.bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
      }
      try #require(bound == 0)
      try #require(Darwin.listen(listenFD, 4) == 0)
    }

    func close() {
      Darwin.close(listenFD)
      try? FileManager.default.removeItem(at: dir)
    }
  }

  private nonisolated static func readExact(_ fd: Int32, count: Int) -> [UInt8]? {
    var out = [UInt8](repeating: 0, count: count)
    var offset = 0
    while offset < count {
      let n = Darwin.read(fd, &out[offset], count - offset)
      if n > 0 {
        offset += n
      } else if n < 0, errno == EINTR {
        continue
      } else {
        return nil
      }
    }
    return out
  }

  @concurrent private static func acceptGrantAndRecord(listenFD: Int32) async -> PeerTranscript {
    let client = Darwin.accept(listenFD, nil, nil)
    guard client >= 0 else { return PeerTranscript(claim: nil, input: nil, resize: nil) }
    defer { Darwin.close(client) }
    let claim = readExact(client, count: 8)
    var grant: [UInt8] = [1, 0x47, 0, 0] + Array("HELLO".utf8)
    _ = Darwin.write(client, &grant, grant.count)
    let resize = readExact(client, count: 8)
    let input = readExact(client, count: 8)
    return PeerTranscript(claim: claim, input: input, resize: resize)
  }

  @concurrent private static func acceptAndReply(
    listenFD: Int32,
    requestBytes: Int,
    reply: [UInt8]?
  ) async -> [UInt8]? {
    let client = Darwin.accept(listenFD, nil, nil)
    guard client >= 0 else { return nil }
    defer { Darwin.close(client) }
    let request = readExact(client, count: requestBytes)
    if var reply, !reply.isEmpty {
      _ = Darwin.write(client, &reply, reply.count)
    }
    return request
  }

  @concurrent private static func acceptWideThenLegacy(
    listenFD: Int32,
    legacyReply: [UInt8]?
  ) async -> ([UInt8]?, [UInt8]?) {
    let wide = await acceptAndReply(listenFD: listenFD, requestBytes: 8, reply: nil)
    let legacy = await acceptAndReply(listenFD: listenFD, requestBytes: 4, reply: legacyReply)
    return (wide, legacy)
  }

  @Test func directAttachStreamsOutputAndEncodesInputAndResize() async throws {
    let server = try MockSocketServer()
    defer { server.close() }
    let identity = try #require(SocketIdentity(server.path))

    async let peerResult = Self.acceptGrantAndRecord(listenFD: server.listenFD)

    var received: [UInt8] = []
    var refused = false
    let transport = LocalRostaTransport(
      socketPath: server.path,
      expectedIdentity: identity,
      onOutput: { received.append(contentsOf: $0) },
      onRefused: { refused = true },
      onDisconnect: { _ in }
    )
    transport.start(columns: 100, rows: 32)
    transport.send(Array("ab".utf8))
    transport.resize(columns: 120, rows: 40)
    transport.resize(columns: 120, rows: 40) // deduplicated

    let transcript = await peerResult
    for _ in 0 ..< 50 where String(bytes: received, encoding: .utf8)?.contains("HELLO") != true {
      try? await Task.sleep(for: .milliseconds(10))
    }
    transport.close()

    #expect(!refused)
    #expect(transcript.claim == [1, 0x4E, 0, 0, 0, 100, 0, 32])
    #expect(transcript.input == [1, 0x49, UInt8(ascii: "a"), 0, 1, 0x49, UInt8(ascii: "b"), 0])
    #expect(transcript.resize == [1, 0x51, 0, 0, 0, 120, 0, 40])
    #expect(String(bytes: received, encoding: .utf8)?.contains("HELLO") == true)
  }

  @concurrent private static func acceptGrantAndReadInput(listenFD: Int32) async -> ([UInt8]?, [UInt8]?) {
    let client = Darwin.accept(listenFD, nil, nil)
    guard client >= 0 else { return (nil, nil) }
    defer { Darwin.close(client) }
    let claim = readExact(client, count: 8)
    var grant: [UInt8] = [1, 0x47, 0, 0]
    _ = Darwin.write(client, &grant, grant.count)
    return (claim, readExact(client, count: 4))
  }

  /// A reattach waits before it connects. Input typed meanwhile must reach the keeper after the grant, not be lost.
  @Test func inputSentBeforeADelayedConnectArrivesAfterTheGrant() async throws {
    let server = try MockSocketServer()
    defer { server.close() }
    let identity = try #require(SocketIdentity(server.path))
    let transport = LocalRostaTransport(
      socketPath: server.path, expectedIdentity: identity, onOutput: { _ in }, onRefused: {}, onDisconnect: { _ in }
    )
    transport.start(columns: 80, rows: 24, after: .milliseconds(300))
    transport.send(Array("x".utf8))
    let (claim, input) = await Self.acceptGrantAndReadInput(listenFD: server.listenFD)
    transport.close()

    #expect(claim == [1, 0x4E, 0, 0, 0, 80, 0, 24])
    #expect(input == [1, 0x49, UInt8(ascii: "x"), 0])
  }

  @concurrent private static func acceptGrantAndHold(listenFD: Int32) async -> Int32 {
    let client = Darwin.accept(listenFD, nil, nil)
    guard client >= 0 else { return -1 }
    _ = readExact(client, count: 8)
    var grant: [UInt8] = [1, 0x47, 0, 0]
    _ = Darwin.write(client, &grant, grant.count)
    return client
  }

  /// A keeper that holds a keystroke reads nothing more from the controller. Input queued past the transport's
  /// bound is lost, and the transport says so instead of reporting a plain drop that Workspace would reattach.
  @Test func inputQueuedPastTheBoundEndsWithItsOwnReason() async throws {
    let server = try MockSocketServer()
    defer { server.close() }
    let identity = try #require(SocketIdentity(server.path))
    var ended: LocalRostaTransport.Disconnect?
    let transport = LocalRostaTransport(
      socketPath: server.path, expectedIdentity: identity, onOutput: { _ in }, onRefused: {},
      onDisconnect: { ended = $0 }
    )
    transport.start(columns: 80, rows: 24)
    let client = await Self.acceptGrantAndHold(listenFD: server.listenFD)
    defer { Darwin.close(client) }
    try await Task.sleep(for: .milliseconds(100))
    for _ in 0 ..< 10 {
      transport.send([UInt8](repeating: UInt8(ascii: "x"), count: 8000))
    }
    for _ in 0 ..< 250 where ended == nil {
      try? await Task.sleep(for: .milliseconds(20))
    }
    transport.close()
    #expect(ended == .inputOverflow)
  }

  @Test func wideAttachEOFBeforeGrantFallsBackToLegacyAttach() async throws {
    let server = try MockSocketServer()
    defer { server.close() }
    let identity = try #require(SocketIdentity(server.path))

    let grant: [UInt8] = [1, 0x47, 0, 0] + Array("LEGACY".utf8)
    async let frames = Self.acceptWideThenLegacy(listenFD: server.listenFD, legacyReply: grant)

    var received: [UInt8] = []
    var refused = false
    let transport = LocalRostaTransport(
      socketPath: server.path,
      expectedIdentity: identity,
      onOutput: { received.append(contentsOf: $0) },
      onRefused: { refused = true },
      onDisconnect: { _ in }
    )
    transport.start(columns: 200, rows: 80)
    let (wideClaim, legacyClaim) = await frames
    for _ in 0 ..< 50 where String(bytes: received, encoding: .utf8)?.contains("LEGACY") != true {
      try? await Task.sleep(for: .milliseconds(10))
    }
    transport.close()

    #expect(!refused)
    #expect(wideClaim == [1, 0x4E, 0, 0, 0, 200, 0, 80])
    #expect(legacyClaim == [1, 0x4C, 160, 64])
    #expect(String(bytes: received, encoding: .utf8)?.contains("LEGACY") == true)
  }

  @Test func eofBeforeGrantInvokesRefusedFallback() async throws {
    let server = try MockSocketServer()
    defer { server.close() }
    let identity = try #require(SocketIdentity(server.path))

    async let frames = Self.acceptWideThenLegacy(listenFD: server.listenFD, legacyReply: nil)

    var refused = false
    var disconnected = false
    let transport = LocalRostaTransport(
      socketPath: server.path,
      expectedIdentity: identity,
      onOutput: { _ in },
      onRefused: { refused = true },
      onDisconnect: { _ in disconnected = true }
    )
    transport.start(columns: 80, rows: 24)
    let (wideClaim, legacyClaim) = await frames
    for _ in 0 ..< 50 where !refused && !disconnected {
      try? await Task.sleep(for: .milliseconds(10))
    }
    transport.close()

    #expect(wideClaim == [1, 0x4E, 0, 0, 0, 80, 0, 24])
    #expect(legacyClaim == [1, 0x4C, 80, 24])
    #expect(refused)
    #expect(!disconnected)
  }

  @Test func busyReceiptDisconnectsWithoutRefusalFallback() async throws {
    let server = try MockSocketServer()
    defer { server.close() }
    let identity = try #require(SocketIdentity(server.path))

    async let accepted = Self.acceptAndReply(listenFD: server.listenFD, requestBytes: 8, reply: [1, 0x42, 0, 0])

    var refused = false
    var busySeen: LocalRostaTransport.Disconnect?
    let transport = LocalRostaTransport(
      socketPath: server.path,
      expectedIdentity: identity,
      onOutput: { _ in },
      onRefused: { refused = true },
      onDisconnect: { busySeen = $0 }
    )
    transport.start(columns: 80, rows: 24)
    _ = await accepted
    for _ in 0 ..< 50 where busySeen == nil && !refused {
      try? await Task.sleep(for: .milliseconds(10))
    }
    transport.close()

    #expect(!refused)
    #expect(busySeen == .busy)
  }
}
