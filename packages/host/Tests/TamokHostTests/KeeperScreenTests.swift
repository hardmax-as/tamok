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

@Suite(.timeLimit(.minutes(5)))
struct KeeperScreenTests {
  private func peers() throws -> (FileHandle, FileHandle) {
    var pair = [Int32](repeating: -1, count: 2)
    try #require(socketpair(AF_UNIX, PlatformSocket.stream, 0, &pair) == 0)
    let handles = pair.map { FileHandle(fileDescriptor: $0, closeOnDealloc: true) }
    try #require(fcntl(pair[0], F_SETFL, O_NONBLOCK) == 0)
    // The tests write whole frames (up to 64 KiB) synchronously from async code. With the default 8 KiB buffer
    // such a write blocks a cooperative thread until the reader drains it, and forever once the reader has given
    // up at its deadline, which froze a loaded parallel run (TAM-159). Room for the largest frame means it never
    // blocks.
    var room: Int32 = 256 * 1024
    let size = socklen_t(MemoryLayout<Int32>.size)
    try #require(setsockopt(pair[1], SOL_SOCKET, SO_SNDBUF, &room, size) == 0)
    try #require(setsockopt(pair[0], SOL_SOCKET, SO_RCVBUF, &room, size) == 0)
    return (handles[0], handles[1])
  }

  @Test func requiresWholeHeaderValidGeometryExactUtf8AndEOF() async throws {
    let header: [UInt8] = [1, 0x53, 90, 30, 0, 0, 0, 3]
    let valid = header + Array("界".utf8)
    let malformed: [[UInt8]] = [
      [], Array(header.dropLast()), [2] + valid.dropFirst(), [1, 0x41] + valid.dropFirst(2),
      [1, 0x53, 0, 30, 0, 0, 0, 0], [1, 0x53, 161, 1, 0, 0, 0, 0],
      [1, 0x53, 90, 65, 0, 0, 0, 0], [1, 0x53, 90, 0, 0, 0, 0, 0],
      [1, 0x53, 1, 1, 0, 1, 0, 1], header + [1, 2], header + [1, 2, 3, 4], header + [255, 255, 255],
    ]
    for packet in malformed {
      let (reader, peer) = try peers()
      try peer.write(contentsOf: Data(packet))
      try peer.close()
      await #expect(throws: KeeperScreen.Invalid.self) { try await KeeperScreen.read(reader, sessionID: "bad") }
    }
    let (reader, peer) = try peers()
    async let snapshot = KeeperScreen.read(reader, sessionID: "split")
    for byte in valid {
      try peer.write(contentsOf: [byte])
      try await Task.sleep(for: .milliseconds(12))
    }
    try peer.close()
    let result = try await snapshot
    #expect(result.columns == 90 && result.rows == 30 && result.vt == "界" && result.sessionId == "split")
  }

  @Test func acceptsExactly64KiBAndEmptyGrid() async throws {
    for length in [0, 65536] {
      let (reader, peer) = try peers()
      async let snapshot = KeeperScreen.read(reader, sessionID: "boundary")
      try peer.write(contentsOf: Data([1, 0x53, 160, 64, 0, UInt8(length >> 16), 0, 0]))
      try peer.write(contentsOf: Data(repeating: 65, count: length))
      try peer.close()
      let result = try await snapshot
      #expect(result.vt.utf8.count == length && result.rows == 64 && result.columns == 160)
    }
  }

  @Test func interactiveReadStopsAtFrameBoundaryOnAnOpenSocket() async throws {
    let (reader, peer) = try peers()
    let header: [UInt8] = [1, 0x53, 80, 24, 0, 0, 0, 3]
    async let first = KeeperScreen.grid(reader, oneShot: false)
    for byte in header + [65, 66] {
      try peer.write(contentsOf: [byte])
      try await Task.sleep(for: .milliseconds(5))
    }
    try peer.write(contentsOf: [67] + header + [68, 69, 70])
    let grid = try await first
    #expect(grid.columns == 80 && grid.rows == 24 && grid.vt == Data([65, 66, 67]))
    #expect(try await KeeperScreen.grid(reader, oneShot: false).vt == Data([68, 69, 70]))
  }

  @Test func incompleteInteractiveFrameExpiresOnItsOriginalDeadline() async throws {
    let (reader, peer) = try peers()
    let start = ContinuousClock.now
    async let result = KeeperScreen.grid(reader, oneShot: false)
    try peer.write(contentsOf: [1, 0x53, 80, 24, 0, 0, 0, 3])
    try await Task.sleep(for: .milliseconds(1250))
    try peer.write(contentsOf: [65])
    do {
      _ = try await result
      Issue.record("Stalled interactive payload was accepted")
    } catch is KeeperScreen.Invalid {
      let elapsed = start.duration(to: .now)
      #expect(elapsed >= .seconds(2) && elapsed < .seconds(3))
    }
  }

  @Test func cancelledReadReturnsItsDescriptorAndPeerCloseFailsAPartialFrame() async throws {
    let (reader, peer) = try peers()
    let task = Task { try await KeeperScreen.grid(reader, oneShot: false) }
    try await Task.sleep(for: .milliseconds(30))
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    // Only the caller owns this descriptor. A completed cancellation leaves no competing reader.
    try peer.write(contentsOf: [1, 0x53, 80, 24, 0, 0, 0, 0])
    #expect(try await KeeperScreen.grid(reader, oneShot: false).vt.isEmpty)
    try peer.write(contentsOf: [1, 0x53])
    try peer.close()
    await #expect(throws: KeeperScreen.Invalid.self) { try await KeeperScreen.grid(reader, oneShot: false) }
  }

  @Test func keeperSocketRefusesAWritableTurnAfterPeerCloseWithoutSigpipe() throws {
    let root = try keeperScratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let session = root.appending(path: "shell")
    try SecureFile.ensureDirectory(session)
    let listener = try keeperListener(session.appending(path: "keeper.v1"))
    let directory = KeeperDirectory(path: root.path)
    let endpoint = try #require(directory.endpoints()["shell"])
    let handle = try #require(directory.connect(endpoint, name: "shell", request: .screen))
    let peer = try acceptKeeperTestPeer(listener)
    #expect(try peer.read(upToCount: 4) == Data([1, 0x53, 0, 0]))
    #if canImport(Darwin)
      var option: Int32 = 0
      var size = socklen_t(MemoryLayout.size(ofValue: option))
      try #require(getsockopt(handle.fileDescriptor, SOL_SOCKET, SO_NOSIGPIPE, &option, &size) == 0 && option != 0)
    #endif
    try peer.close()
    var byte: UInt8 = 0
    #expect(send(handle.fileDescriptor, &byte, 1, PlatformSocket.sendNoSignalFlags) == -1 && errno == EPIPE)
  }

  @Test func stalledScreenDoesNotBlockAnotherSessionsScreenOrStatus() async throws {
    let root = try keeperScratch()
    defer { try? FileManager.default.removeItem(at: root) }
    func listener(_ name: String) throws -> FileHandle {
      let dir = root.appending(path: name)
      try SecureFile.ensureDirectory(dir)
      return try keeperListener(dir.appending(path: "keeper.v1"))
    }
    let slow = try listener("slow")
    let fast = try listener("fast")
    let source = KeeperSource(path: root.path)
    _ = await source.discover()
    let slowWatch = try acceptKeeperTestPeer(slow)
    let fastWatch = try acceptKeeperTestPeer(fast)
    for peer in [slowWatch, fastWatch] {
      try peer.write(contentsOf: Data("screen-v1\nnone\n".utf8))
    }
    let follow = Task { for await _ in source.changes() {} }
    defer { follow.cancel() }
    try await eventually { await source.discover().count == 2 }
    async let stalled = source.screen(sessionID: "slow")
    let slowReader = try acceptKeeperTestPeer(slow)
    // A complete empty screen without EOF must expire on the original deadline.
    try slowReader.write(contentsOf: Data([1, 0x53, 80, 24, 0, 0, 0, 0]))
    async let healthy = source.screen(sessionID: "fast")
    let fastReader = try acceptKeeperTestPeer(fast)
    #expect(try fastReader.read(upToCount: 4) == Data([1, 0x53, 0, 0]))
    try fastReader.write(contentsOf: Data([1, 0x53, 80, 24, 0, 0, 0, 1, 65]))
    try fastReader.close()
    let result = try await healthy
    #expect(result?.vt == "A")
    try fastWatch.write(contentsOf: Data("working\t\t\t\t\tupdated\n".utf8))
    try await eventually { await source.discover().first { $0.id == "fast" }?.preview == "updated" }
    #expect(try slowReader.read(upToCount: 4) == Data([1, 0x53, 0, 0]))
    var ready = pollfd(fd: slowReader.fileDescriptor, events: Int16(POLLIN), revents: 0)
    #expect(poll(&ready, 1, 0) == 0) // The slow request is still outstanding.
    do {
      _ = try await stalled
      Issue.record("Expected timeout waiting for EOF")
    } catch is KeeperScreen.Invalid {}
  }
}
