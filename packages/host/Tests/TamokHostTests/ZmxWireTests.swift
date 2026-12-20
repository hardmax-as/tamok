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
struct ZmxWireTests {
  @Test(.timeLimit(.minutes(1)), arguments: [ZmxInstallation.ABI.packed081, .version1])
  func infoAndInputUseTheSameABI(_ abi: ZmxInstallation.ABI) async throws {
    let root = try keeperScratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let path = root.appending(path: "fixture")
    let listener = try keeperListener(path)
    // The real peer check requires the listed child PID to belong to the listening process.
    let child = Process()
    child.executableURL = URL(filePath: "/bin/sleep")
    child.arguments = ["30"]
    let (exits, exit) = AsyncStream.makeStream(of: Bool.self)
    child.terminationHandler = { _ in
      exit.yield(true)
      exit.finish()
    }
    try child.run()
    do {
      defer {
        #if os(Linux)
          kill(child.processIdentifier, SIGKILL)
        #else
          child.terminate()
        #endif
      }
      try await checkExchange(abi, pid: child.processIdentifier, path: path, listener: listener)
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(10)) { exit.finish() }
    var iterator = exits.makeAsyncIterator()
    #expect(await iterator.next() == true, "Fixture child did not report its exit")
  }

  private func checkExchange(
    _ abi: ZmxInstallation.ABI, pid: pid_t, path: URL, listener: FileHandle
  ) async throws {
    async let opening = ZmxInteractive.open(path: path.path, pid: pid, created: 123, shell: pid, abi: abi)
    let probe = try acceptKeeperTestPeer(listener)
    let version: UInt8 = abi == .version1 ? 1 : 0
    #expect(try probe.read(upToCount: 8) == Data([6, version, 0, 0, 0, 0, 0, 0]))

    // Independent wire fixtures: Info is 0x228 bytes, with child PID at 8 and creation time at 528.
    let header: [UInt8] = abi == .version1 ? [6, 1, 0, 0, 40, 2, 0, 0] : [6, 40, 2, 0, 0, 0, 0, 0]
    var info = Data(count: 552)
    withUnsafeBytes(of: pid.littleEndian) { info.replaceSubrange(8 ..< 12, with: $0) }
    info[528] = 123
    info[545] = version
    try probe.write(contentsOf: Data(header) + info)
    let terminal = try await opening
    try terminal.input(Data([65, 66]))
    // Send is one-way. Its peer has already closed, so drain the queued bytes without setting socket options.
    var ready = pollfd(fd: listener.fileDescriptor, events: Int16(POLLIN), revents: 0)
    try #require(poll(&ready, 1, 1000) == 1)
    let fd = accept(listener.fileDescriptor, nil, nil)
    try #require(fd >= 0)
    let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try #require(fcntl(fd, F_SETFL, O_NONBLOCK) == 0)
    let send: [UInt8] = abi == .version1 ? [18, 1, 0, 0, 2, 0, 0, 0] : [18, 2, 0, 0, 0, 0, 0, 0]
    #expect(try input.readToEnd() == Data(send + [65, 66]))
    try await checkFinalScreen(abi, terminal: terminal, listener: listener, send: Data(send + [65, 66]))
  }

  private func checkFinalScreen(
    _ abi: ZmxInstallation.ABI, terminal: ZmxInteractive, listener: FileHandle, send: Data
  ) async throws {
    for screen in [Data("ready".utf8), Data("Do you want to proceed?".utf8), Data([0xFF])] {
      let write = Task { try terminal.inputIfClear(Data([65, 66])) {} }
      let channel = try acceptKeeperTestPeer(listener)
      let request = abi.header(tag: 22, length: 8) + Data(repeating: 0, count: 8)
      #expect(try channel.read(upToCount: 16) == request)
      try channel.write(contentsOf: abi.header(tag: 22, length: UInt32(screen.count)) + screen)
      let clear = screen == Data("ready".utf8)
      if clear {
        try await write.value
      } else {
        await #expect(throws: TerminalInputCheck.unavailable) { try await write.value }
      }
      let delivered = try channel.readToEnd() ?? Data()
      #expect(delivered == (clear ? send : Data()))
    }
  }

  @Test func versionedCaptureHeaderAndVersionChecks() throws {
    let abi = ZmxInstallation.ABI.version1
    #expect(abi.header(tag: 22, length: 8) == Data([22, 1, 0, 0, 8, 0, 0, 0]))
    #expect(try abi.payloadLength(Data([22, 1, 0, 0, 40, 0, 0, 0])) == 40)
    #expect(throws: SourceError.notSupported) { try abi.payloadLength(Data([22, 0, 0, 0, 40, 0, 0, 0])) }
  }
}
