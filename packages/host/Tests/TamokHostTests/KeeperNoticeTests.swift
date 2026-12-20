#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// A keyboard grant claimed with J 0 1 interleaves at most one U frame per S reply.
@Suite(.timeLimit(.minutes(5)))
struct KeeperNoticeTests {
  private let screenRequest = Data([1, 0x53, 0, 0])
  private let notice = Data(KeeperScreen.noticeFrame)

  private func withPeer(notices: Bool = true, _ body: (KeeperInteractive, FileHandle, URL) async throws -> Void)
    async throws
  {
    let root = try keeperScratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let session = root.appending(path: "shell")
    try SecureFile.ensureDirectory(session)
    let path = session.appending(path: "keeper.v1")
    let listener = try keeperListener(path)
    let directory = KeeperDirectory(path: root.path)
    let endpoint = try #require(directory.endpoints()["shell"])
    let handle = try #require(directory.connect(endpoint, name: "shell", request: .screen))
    let peer = try acceptKeeperTestPeer(listener)
    try checkRequests(1, from: peer)
    let terminal = KeeperInteractive(
      handle: handle, directory: directory, endpoint: endpoint, name: "shell", notices: notices
    )
    try await body(terminal, peer, path)
  }

  private func checkRequests(_ count: Int, from peer: FileHandle) throws {
    let expected = Data((0 ..< count).flatMap { _ in screenRequest })
    var bytes = [UInt8](repeating: 0, count: expected.count)
    let received = recv(peer.fileDescriptor, &bytes, expected.count, Int32(MSG_WAITALL))
    try #require(received == expected.count && Data(bytes) == expected)
  }

  private func requireNothingMore(from peer: FileHandle) {
    var extra: UInt8 = 0
    #expect(recv(peer.fileDescriptor, &extra, 1, Int32(MSG_DONTWAIT)) == -1 && errno == EAGAIN)
  }

  private func frame(_ byte: UInt8) -> Data {
    Data([1, 0x53, 80, 24, 0, 0, 0, 1, byte])
  }

  @Test func aScreenSkipsANoticeQueuedBeforeItsReply() async throws {
    try await withPeer { terminal, peer, _ in
      try peer.write(contentsOf: notice + frame(65) + notice)
      #expect(try await terminal.screen() == TerminalGrid(columns: 80, rows: 24, vt: Data([65])))
      try checkRequests(1, from: peer)
      // The notice after the reply is fresh and stays for the next wait.
      #expect(try await terminal.change(until: .now + .seconds(1)))
      requireNothingMore(from: peer)
    }
  }

  @Test func aChangeWaitEndsOnANoticeOrAtItsDeadline() async throws {
    try await withPeer { terminal, peer, _ in
      let start = ContinuousClock.now
      #expect(try await terminal.change(until: start + .milliseconds(60)) == false)
      #expect(start.duration(to: .now) >= .milliseconds(60))
      let waiting = Task { try await terminal.change(until: .now + .seconds(5)) }
      try await Task.sleep(for: .milliseconds(30))
      let sent = ContinuousClock.now
      try peer.write(contentsOf: notice)
      #expect(try await waiting.value)
      #expect(sent.duration(to: .now) < .seconds(2))
      requireNothingMore(from: peer)
    }
  }

  @Test func aCancelledWaitLeavesTheNextScreenAligned() async throws {
    try await withPeer { terminal, peer, _ in
      let waiting = Task { try await terminal.change(until: .now + .seconds(2)) }
      try await Task.sleep(for: .milliseconds(30))
      waiting.cancel()
      await #expect(throws: CancellationError.self) { try await waiting.value }
      try peer.write(contentsOf: notice + frame(66))
      #expect(try await terminal.screen().vt == Data([66]))
      try checkRequests(1, from: peer)
    }
  }

  @Test func anythingButANoticeOutsideAReplyClosesTheGrant() async throws {
    for bytes in [Data([1, 0x53, 80, 24]), Data([1, 0x55, 0, 1]), Data([1, 0x55])] {
      try await withPeer { terminal, peer, _ in
        try peer.write(contentsOf: bytes)
        if bytes.count < 4 {
          try peer.close()
        }
        await #expect(throws: KeeperScreen.Invalid.self) { try await terminal.change(until: .now + .seconds(2)) }
      }
    }
  }

  @Test func aReplacedPathRefusesTheWait() async throws {
    try await withPeer { terminal, peer, path in
      try FileManager.default.moveItem(at: path, to: path.deletingLastPathComponent().appending(path: "old"))
      try peer.write(contentsOf: notice)
      await #expect(throws: SourceError.self) { try await terminal.change(until: .now + .seconds(1)) }
    }
  }

  @Test func aPhoneFollowerReadsOneGridPerNotice() async throws {
    let root = try keeperScratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let session = root.appending(path: "shell")
    try SecureFile.ensureDirectory(session)
    let listener = try keeperListener(session.appending(path: "keeper.v1"))
    let directory = KeeperDirectory(path: root.path)
    let endpoint = try #require(directory.endpoints()["shell"])
    let handle = try #require(directory.connect(endpoint, name: "shell", request: .changeWatch))
    let peer = try acceptKeeperTestPeer(listener)
    #expect(try peer.read(upToCount: 4) == Data([1, 0x53, 0, 1]))
    let follower = KeeperScreenFollower(handle: handle, directory: directory, endpoint: endpoint, name: "shell")
    defer { follower.close() }
    try peer.write(contentsOf: frame(65))
    #expect(try await follower.first().vt == "A")
    #expect(try await follower.next(until: .now + .milliseconds(50))?.vt == nil)
    try peer.write(contentsOf: notice)
    async let changed = follower.next(until: .now + .seconds(2))
    try checkRequests(1, from: peer)
    try peer.write(contentsOf: frame(66))
    let snapshot = try #require(try await changed)
    #expect(snapshot.vt == "B" && snapshot.columns == 80 && snapshot.rows == 24)
    requireNothingMore(from: peer)
  }

  @Test func aGrantWithoutNoticesPollsAndNeverReadsTheSocket() async throws {
    try await withPeer(notices: false) { terminal, peer, _ in
      try peer.write(contentsOf: frame(67))
      #expect(try await terminal.change(until: .now + .seconds(1)))
      #expect(try await terminal.change(until: .now + .milliseconds(2)) == false)
      #expect(try await terminal.screen().vt == Data([67]))
      try checkRequests(1, from: peer)
    }
  }
}
