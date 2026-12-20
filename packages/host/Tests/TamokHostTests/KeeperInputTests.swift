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

@Suite(.timeLimit(.minutes(5)))
struct KeeperInputTests {
  @Test func oversizedManagedCommandHasADefinitePreWriteReceipt() async throws {
    #expect(try KeeperInput.payload(String(repeating: "x", count: 1023)).count == 1023)
    let gate = WriteGate()
    do {
      _ = try KeeperInput.payload(String(repeating: "x", count: 1024))
      Issue.record("The keeper admitted an oversized command")
    } catch let error as WireError {
      await gate.record(deviceId: "phone", requestId: "send", result: error)
      let receipt = try #require(await gate.receipt(deviceId: "phone", originalId: "send"))
      #expect(receipt.code == .tooLarge && receipt.noSessionInput == true)
    }
  }

  @Test func receiptLossAfterGrantIsUncertainAndNeverReplayed() async throws {
    let (controller, keeper) = try sockets()
    defer { try? keeper.close() }
    let command = try KeeperInput.payload("one\ntwo")
    try keeper.write(contentsOf: Data([1, 0x47, 0, 0]))
    try #require(shutdown(keeper.fileDescriptor, Int32(SHUT_WR)) == 0)
    await #expect(throws: KeeperInput.uncertain) { try await KeeperInput.deliver(command, to: controller) { true } }
    try controller.close()
    #expect(try keeper.readToEnd() == Data(command))
  }

  @Test(arguments: [true, false]) func refusalOrStaleTargetReceivesNoInput(stale: Bool) async throws {
    let (controller, keeper) = try sockets()
    defer { try? controller.close(); try? keeper.close() }
    try keeper.write(contentsOf: Data([1, stale ? 0x47 : 0x46, 0, 0]))
    await #expect(throws: KeeperInput.noGrant) { try await KeeperInput.deliver([65], to: controller) { !stale } }
    var byte: UInt8 = 0
    #expect(recv(keeper.fileDescriptor, &byte, 1, Int32(MSG_DONTWAIT)) < 0 && errno == EAGAIN)
  }

  @Test func zeroByteWriteHasADefiniteRefusalReceipt() async throws {
    let (controller, keeper) = try sockets()
    defer { try? controller.close(); try? keeper.close() }
    try keeper.write(contentsOf: Data([1, 0x47, 0, 0, 1, 0x46, 0, 0]))
    await #expect(throws: WireError(
      code: .refused,
      message: "rosta could not write to the shell.",
      noSessionInput: true
    )) {
      try await KeeperInput.deliver([65], to: controller) { true }
    }
  }

  private func sockets() throws -> (FileHandle, FileHandle) {
    var fds: [Int32] = [-1, -1]
    try #require(socketpair(AF_UNIX, PlatformSocket.stream, 0, &fds) == 0)
    let controller = FileHandle(fileDescriptor: fds[0], closeOnDealloc: true)
    let keeper = FileHandle(fileDescriptor: fds[1], closeOnDealloc: true)
    try #require(fcntl(fds[0], F_SETFL, O_NONBLOCK) == 0)
    var timeout = timeval(tv_sec: 3, tv_usec: 0)
    try #require(
      setsockopt(fds[1], SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout))) ==
        0
    )
    return (controller, keeper)
  }
}
