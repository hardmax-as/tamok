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

/// Progressive attach (`01 'F'`) framing, newest-first scrollback assembly, and live Rosta verification (TAM-252).
@Suite(.timeLimit(.minutes(5)))
struct KeeperReadyScrollbackTests {
  @Test func decodesSegmentedVisibleScreenReadyLiveOutputAndNewestFirstScrollback() throws {
    var wire = Data()
    wire.append(contentsOf: [1, 0x56, 80, 24, 0, 0, 0, 5])
    wire.append(Data("hello".utf8))
    wire.append(contentsOf: [1, 0x59, 1, 0])
    wire.append(be64(1024))
    wire.append(be64(256))
    wire.append(contentsOf: [1, 0x4F, 0, 0, 0, 0, 0, 4])
    wire.append(Data("live".utf8))
    wire.append(contentsOf: [1, 0x42, 0, 0])
    wire.append(be64(100))
    wire.append(be32(0))
    wire.append(be32(6))
    wire.append(Data("line2\n".utf8))
    wire.append(contentsOf: [1, 0x42, 0, 0])
    wire.append(be64(0))
    wire.append(be32(1))
    wire.append(be32(6))
    wire.append(Data("line1\n".utf8))
    wire.append(contentsOf: [1, 0x45, 0, 0])
    wire.append(be64(12))

    var decoder = KeeperProgressiveDecoder()
    var frames: [KeeperProgressiveFrame] = []
    for byte in wire {
      try frames.append(contentsOf: decoder.append(Data([byte])))
    }

    #expect(frames.count == 6)
    #expect(frames[0] == .visibleScreen(TerminalGrid(columns: 80, rows: 24, vt: Data("hello".utf8))))
    #expect(frames[1] == .ready(granted: true, anchorSeq: 1024, scrollbackBytes: 256))
    #expect(frames[2] == .liveOutput(Data("live".utf8)))

    var assembler = KeeperScrollbackAssembler()
    for frame in frames {
      try assembler.apply(frame)
    }
    #expect(assembler.isComplete)
    #expect(!assembler.truncated)
    #expect(assembler.chunkCount == 2)
    #expect(assembler.totalBytesReceived == 12)
    #expect(assembler.chronologicalText() == "line1\nline2\n")
  }

  @Test func rejectsMalformedOversizedAndOutOfOrderFrames() throws {
    var badVersion = KeeperProgressiveDecoder()
    #expect(throws: KeeperProgressiveError.invalidFrame) {
      _ = try badVersion.append(Data([2, 0x56, 80, 24, 0, 0, 0, 0]))
    }

    var oversized = KeeperProgressiveDecoder()
    #expect(throws: KeeperProgressiveError.invalidFrame) {
      _ = try oversized.append(Data([1, 0x56, 80, 24, 0x00, 0x02, 0x00, 0x00]))
    }

    var busyDecoder = KeeperProgressiveDecoder()
    let busyFrames = try busyDecoder.append(Data([1, 0x42, 0, 0]))
    #expect(busyFrames == [.busy])

    var assembler = KeeperScrollbackAssembler()
    #expect(throws: KeeperProgressiveError.outOfOrderScrollback) {
      try assembler.apply(.scrollbackChunk(olderCursor: 10, sequence: 1, text: "wrong-seq\n"))
    }
  }

  @Test func liveRostaDeliversImmediateReadyUnblockedEchoAndNewestFirstScrollback() async throws {
    guard let keeperPath = ProcessInfo.processInfo.environment["TAMOK_TEST_KEEPER"],
          !keeperPath.isEmpty
    else { return }

    let root = URL(fileURLWithPath: "/private/tmp")
      .appendingPathComponent("tamok-ready-\(UUID().uuidString.prefix(8))")
    let sessionDir = root.appendingPathComponent("live")
    try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: sessionDir.path)
    defer { try? FileManager.default.removeItem(at: root) }

    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: keeperPath)
    proc.arguments = ["--shell"]
    proc.currentDirectoryURL = sessionDir
    proc.environment = [:]
    try proc.run()
    defer {
      if proc.isRunning {
        proc.terminate()
      }
      proc.waitUntilExit()
    }

    let directory = KeeperDirectory(path: root.path)
    let endpoint = try await waitForEndpoint(directory: directory, name: "live")
    let token = try #require(connectToken(directory: directory, endpoint: endpoint, name: "live"))
    try await seedScrollback(directory: directory, endpoint: endpoint, name: "live", peer: token)

    let reader = try #require(
      directory.connect(endpoint, name: "live", request: .progressiveAttach(columns: 80, rows: 24, peer: token))
    )
    defer { reader.closeFile() }
    let handshake = try await KeeperProgressiveClient.readHandshake(reader)
    #expect(handshake.grid.columns == 80 && handshake.grid.rows == 24)
    #expect(handshake.ready.granted && handshake.ready.scrollbackBytes > 0)

    try sendInput(reader, bytes: Data("printf 'LIVE_%s\\n' ECHO_OK\r".utf8))
    let (liveData, assembler) = try await drainUntilEchoAndComplete(
      reader, handshake: handshake, marker: Data("LIVE_ECHO_OK".utf8)
    )
    #expect(liveData.range(of: Data("LIVE_ECHO_OK".utf8)) != nil)
    #expect(assembler.isComplete && !assembler.truncated)
    let visible = try #require(String(bytes: handshake.grid.vt, encoding: .utf8))
    #expect(visible.contains("hist-0319") && visible.contains("DONE_SEED"))
    let text = assembler.chronologicalText()
    let firstIdx = try #require(text.range(of: "hist-0000")?.lowerBound)
    let laterIdx = try #require(text.range(of: "hist-0290")?.lowerBound)
    #expect(firstIdx < laterIdx)
  }

  private func seedScrollback(
    directory: KeeperDirectory,
    endpoint: KeeperDirectory.Endpoint,
    name: String,
    peer: Data
  ) async throws {
    let writer = try #require(
      directory.connect(endpoint, name: name, request: .progressiveAttach(columns: 80, rows: 24, peer: peer))
    )
    defer { writer.closeFile() }
    let initial = try await KeeperProgressiveClient.readHandshake(writer)
    #expect(initial.ready.granted)
    let cmd = Data("for ((i=0;i<320;i++)); do printf 'hist-%04d\\n' $i; done; printf 'DONE_%s\\n' SEED\r".utf8)
    try sendInput(writer, bytes: cmd)
    var decoder = initial.decoder
    try await waitForLiveMarker(writer, decoder: &decoder, marker: Data("DONE_SEED".utf8))
  }

  private func drainUntilEchoAndComplete(
    _ handle: FileHandle,
    handshake: KeeperProgressiveClient.Handshake,
    marker: Data
  ) async throws -> (Data, KeeperScrollbackAssembler) {
    var decoder = handshake.decoder
    var assembler = KeeperScrollbackAssembler()
    var liveData = Data()
    for frame in handshake.trailing {
      if case let .liveOutput(bytes) = frame {
        liveData.append(bytes)
      }
      try assembler.apply(frame)
    }
    let deadline = ContinuousClock.now + .seconds(8)
    while !assembler.isComplete || liveData.range(of: marker) == nil, ContinuousClock.now < deadline {
      for frame in try await KeeperProgressiveClient.readMore(handle, decoder: &decoder, until: deadline) {
        if case let .liveOutput(bytes) = frame {
          liveData.append(bytes)
        }
        try assembler.apply(frame)
      }
    }
    return (liveData, assembler)
  }

  private func waitForEndpoint(directory: KeeperDirectory, name: String) async throws -> KeeperDirectory.Endpoint {
    let deadline = ContinuousClock.now + .seconds(6)
    while ContinuousClock.now < deadline {
      if let endpoint = directory.endpoints()[name] {
        return endpoint
      }
      try await Task.sleep(for: .milliseconds(25))
    }
    throw KeeperScreen.Invalid.response
  }

  private func connectToken(directory: KeeperDirectory, endpoint: KeeperDirectory.Endpoint, name: String) -> Data? {
    guard let handle = directory.connect(endpoint, name: name, request: .status) else { return nil }
    defer { handle.closeFile() }
    return KeeperDirectory.peerToken(handle)
  }

  private func sendInput(_ handle: FileHandle, bytes: Data) throws {
    for byte in bytes {
      var frame: [UInt8] = [1, 0x49, byte, 0]
      let written = send(handle.fileDescriptor, &frame, frame.count, 0)
      guard written == frame.count else { throw KeeperScreen.Invalid.response }
    }
  }

  private func waitForLiveMarker(
    _ handle: FileHandle,
    decoder: inout KeeperProgressiveDecoder,
    marker: Data
  ) async throws {
    var seen = Data()
    let deadline = ContinuousClock.now + .seconds(8)
    while seen.range(of: marker) == nil, ContinuousClock.now < deadline {
      let frames = try await KeeperProgressiveClient.readMore(handle, decoder: &decoder, until: deadline)
      for frame in frames {
        if case let .liveOutput(bytes) = frame {
          seen.append(bytes)
        }
      }
    }
    #expect(seen.range(of: marker) != nil)
  }

  private func be32(_ value: UInt32) -> Data {
    withUnsafeBytes(of: value.bigEndian) { Data($0) }
  }

  private func be64(_ value: UInt64) -> Data {
    withUnsafeBytes(of: value.bigEndian) { Data($0) }
  }
}
