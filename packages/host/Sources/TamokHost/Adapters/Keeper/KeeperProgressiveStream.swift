#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol

/// Progressive attach frames emitted by Tamok Rosta (`01 'F' cols rows`, TAM-252):
/// immediate visible-screen snapshot (`V`) + explicit ready watermark (`Y`), followed by
/// top-priority live raw PTY output (`O`) interleaved with newest-first scrollback chunks (`B`…`E`).
enum KeeperProgressiveFrame: Equatable, Sendable {
  case busy
  case visibleScreen(TerminalGrid)
  case ready(granted: Bool, anchorSeq: UInt64, scrollbackBytes: UInt64)
  case liveOutput(Data)
  case scrollbackChunk(olderCursor: UInt64, sequence: UInt32, text: String)
  case scrollbackComplete(truncated: Bool, totalBytes: UInt64)
}

enum KeeperProgressiveError: Error, Equatable {
  case invalidFrame
  case bufferOverflow
  case outOfOrderScrollback
  case scrollbackLimitExceeded
}

/// Incremental, bounded binary decoder for Rosta's progressive stream (`'F'`).
struct KeeperProgressiveDecoder: Sendable {
  static let maxPayloadBytes = 65536
  static let maxBufferBytes = 131_072

  private var buffer = Data()
  private var sawHandshakeFrame = false

  mutating func append(_ bytes: Data) throws -> [KeeperProgressiveFrame] {
    guard buffer.count + bytes.count <= Self.maxBufferBytes else {
      throw KeeperProgressiveError.bufferOverflow
    }
    buffer.append(bytes)
    var frames: [KeeperProgressiveFrame] = []
    while let frame = try nextFrame() {
      frames.append(frame)
    }
    return frames
  }

  private mutating func nextFrame() throws -> KeeperProgressiveFrame? {
    guard buffer.count >= 4 else { return nil }
    let base = buffer.startIndex
    guard buffer[base] == 1 else { throw KeeperProgressiveError.invalidFrame }
    switch buffer[base + 1] {
    case 0x42: // 'B' — busy rejection (4 bytes before 'V') or scrollback chunk (20 + len bytes)
      return try decodeBusyOrScrollback(base: base)
    case 0x56: // 'V' — visible-screen snapshot (8 + len bytes)
      return try decodeVisibleScreen(base: base)
    case 0x59: // 'Y' — ready watermark (20 bytes)
      return try decodeReady(base: base)
    case 0x4F: // 'O' — live raw PTY output (8 + len bytes)
      return try decodeLiveOutput(base: base)
    case 0x45: // 'E' — scrollback complete (12 bytes)
      return try decodeScrollbackComplete(base: base)
    default:
      throw KeeperProgressiveError.invalidFrame
    }
  }

  private mutating func decodeBusyOrScrollback(base: Data.Index) throws -> KeeperProgressiveFrame? {
    if !sawHandshakeFrame {
      guard buffer[base + 2] == 0, buffer[base + 3] == 0 else { throw KeeperProgressiveError.invalidFrame }
      buffer.removeFirst(4)
      return .busy
    }
    guard buffer.count >= 20 else { return nil }
    guard buffer[base + 2] == 0, buffer[base + 3] == 0 else { throw KeeperProgressiveError.invalidFrame }
    let older = readUInt64(at: base + 4)
    let sequence = readUInt32(at: base + 12)
    let length = Int(readUInt32(at: base + 16))
    guard length > 0, length <= Self.maxPayloadBytes else { throw KeeperProgressiveError.invalidFrame }
    guard buffer.count >= 20 + length else { return nil }
    let payload = buffer[(base + 20) ..< (base + 20 + length)]
    guard let text = String(data: payload, encoding: .utf8) else { throw KeeperProgressiveError.invalidFrame }
    buffer.removeFirst(20 + length)
    return .scrollbackChunk(olderCursor: older, sequence: sequence, text: text)
  }

  private mutating func decodeVisibleScreen(base: Data.Index) throws -> KeeperProgressiveFrame? {
    guard buffer.count >= 8 else { return nil }
    let cols = Int(buffer[base + 2])
    let rows = Int(buffer[base + 3])
    guard (1 ... 160).contains(cols), (1 ... 64).contains(rows) else { throw KeeperProgressiveError.invalidFrame }
    let length = Int(readUInt32(at: base + 4))
    guard length <= Self.maxPayloadBytes else { throw KeeperProgressiveError.invalidFrame }
    guard buffer.count >= 8 + length else { return nil }
    let vt = Data(buffer[(base + 8) ..< (base + 8 + length)])
    buffer.removeFirst(8 + length)
    sawHandshakeFrame = true
    return .visibleScreen(TerminalGrid(columns: cols, rows: rows, vt: vt))
  }

  private mutating func decodeReady(base: Data.Index) throws -> KeeperProgressiveFrame? {
    guard buffer.count >= 20 else { return nil }
    let grantedByte = buffer[base + 2]
    guard grantedByte <= 1, buffer[base + 3] == 0 else { throw KeeperProgressiveError.invalidFrame }
    let anchor = readUInt64(at: base + 4)
    let available = readUInt64(at: base + 12)
    buffer.removeFirst(20)
    sawHandshakeFrame = true
    return .ready(granted: grantedByte == 1, anchorSeq: anchor, scrollbackBytes: available)
  }

  private mutating func decodeLiveOutput(base: Data.Index) throws -> KeeperProgressiveFrame? {
    guard buffer.count >= 8 else { return nil }
    guard buffer[base + 2] == 0, buffer[base + 3] == 0 else { throw KeeperProgressiveError.invalidFrame }
    let length = Int(readUInt32(at: base + 4))
    guard length > 0, length <= Self.maxPayloadBytes else { throw KeeperProgressiveError.invalidFrame }
    guard buffer.count >= 8 + length else { return nil }
    let payload = Data(buffer[(base + 8) ..< (base + 8 + length)])
    buffer.removeFirst(8 + length)
    return .liveOutput(payload)
  }

  private mutating func decodeScrollbackComplete(base: Data.Index) throws -> KeeperProgressiveFrame? {
    guard buffer.count >= 12 else { return nil }
    let truncatedByte = buffer[base + 2]
    guard truncatedByte <= 1, buffer[base + 3] == 0 else { throw KeeperProgressiveError.invalidFrame }
    let total = readUInt64(at: base + 4)
    buffer.removeFirst(12)
    return .scrollbackComplete(truncated: truncatedByte == 1, totalBytes: total)
  }

  private func readUInt32(at offset: Data.Index) -> UInt32 {
    buffer[offset ..< (offset + 4)].reduce(UInt32.zero) { ($0 << 8) | UInt32($1) }
  }

  private func readUInt64(at offset: Data.Index) -> UInt64 {
    buffer[offset ..< (offset + 8)].reduce(UInt64.zero) { ($0 << 8) | UInt64($1) }
  }
}

/// Reassembles newest-first scrollback chunks into exact chronological text within a 64 MiB cap.
struct KeeperScrollbackAssembler: Sendable {
  static let maxBytes = 64 * 1024 * 1024

  private var chunksNewestFirst: [String] = []
  private var expectedSequence: UInt32 = 0
  private var lastOlderCursor: UInt64?
  private(set) var totalBytesReceived = 0
  private(set) var isComplete = false
  private(set) var truncated = false

  var chunkCount: Int {
    chunksNewestFirst.count
  }

  mutating func apply(_ frame: KeeperProgressiveFrame) throws {
    switch frame {
    case let .scrollbackChunk(olderCursor, sequence, text):
      guard !isComplete, sequence == expectedSequence else {
        throw KeeperProgressiveError.outOfOrderScrollback
      }
      if let previous = lastOlderCursor, olderCursor >= previous {
        throw KeeperProgressiveError.outOfOrderScrollback
      }
      let chunkBytes = text.utf8.count
      guard totalBytesReceived + chunkBytes <= Self.maxBytes else {
        throw KeeperProgressiveError.scrollbackLimitExceeded
      }
      chunksNewestFirst.append(text)
      totalBytesReceived += chunkBytes
      expectedSequence &+= 1
      lastOlderCursor = olderCursor
    case let .scrollbackComplete(isTruncated, totalBytes):
      guard !isComplete, totalBytes == UInt64(totalBytesReceived) else {
        throw KeeperProgressiveError.outOfOrderScrollback
      }
      truncated = isTruncated
      isComplete = true
    case .busy, .visibleScreen, .ready, .liveOutput:
      break
    }
  }

  /// Returns all received scrollback chunks concatenated in chronological (oldest-to-newest) order.
  func chronologicalText() -> String {
    chunksNewestFirst.reversed().joined()
  }
}

/// Reads the initial visible-screen + ready handshake from a progressive Rosta connection,
/// failing cleanly with `SourceError.notSupported` on older Rosta binaries that close on `'F'`.
enum KeeperProgressiveClient {
  struct ReadyWatermark: Equatable, Sendable {
    let granted: Bool
    let anchorSeq: UInt64
    let scrollbackBytes: UInt64
  }

  struct Handshake: Sendable {
    let grid: TerminalGrid
    let ready: ReadyWatermark
    let decoder: KeeperProgressiveDecoder
    let trailing: [KeeperProgressiveFrame]
  }

  @concurrent
  static func readHandshake(
    _ handle: FileHandle,
    until deadline: ContinuousClock.Instant = .now + .seconds(2)
  ) async throws -> Handshake {
    var decoder = KeeperProgressiveDecoder()
    var state = HandshakeAccumulator()
    var buffer = [UInt8](repeating: 0, count: 4096)

    while !state.isComplete {
      guard ContinuousClock.now < deadline else { throw KeeperScreen.Invalid.response }
      try Task.checkCancellation()
      guard let count = try await readChunk(handle, into: &buffer) else { continue }
      guard count > 0 else { throw SourceError.notSupported }
      for frame in try decoder.append(Data(bytes: buffer, count: count)) {
        try state.consume(frame)
      }
    }
    guard let grid = state.grid, let ready = state.ready else {
      throw KeeperProgressiveError.invalidFrame
    }
    return Handshake(grid: grid, ready: ready, decoder: decoder, trailing: state.trailing)
  }

  private struct HandshakeAccumulator {
    var grid: TerminalGrid?
    var ready: ReadyWatermark?
    var trailing: [KeeperProgressiveFrame] = []

    var isComplete: Bool {
      grid != nil && ready != nil
    }

    mutating func consume(_ frame: KeeperProgressiveFrame) throws {
      switch frame {
      case .busy:
        throw SourceError.readOnly("Another pane controls terminal input.")
      case let .visibleScreen(visible):
        guard grid == nil else { throw KeeperProgressiveError.invalidFrame }
        grid = visible
      case let .ready(granted, anchor, available):
        guard grid != nil, ready == nil else { throw KeeperProgressiveError.invalidFrame }
        ready = ReadyWatermark(granted: granted, anchorSeq: anchor, scrollbackBytes: available)
      case .liveOutput, .scrollbackChunk, .scrollbackComplete:
        guard ready != nil else { throw KeeperProgressiveError.invalidFrame }
        trailing.append(frame)
      }
    }
  }

  private static func readChunk(_ handle: FileHandle, into buffer: inout [UInt8]) async throws -> Int? {
    let count = PlatformC.read(handle.fileDescriptor, &buffer, buffer.count)
    if count >= 0 {
      return count
    }
    if errno == EINTR {
      return nil
    }
    guard errno == EAGAIN else { throw KeeperScreen.Invalid.response }
    try await Task.sleep(for: .milliseconds(5))
    return nil
  }

  @concurrent
  static func readMore(
    _ handle: FileHandle,
    decoder: inout KeeperProgressiveDecoder,
    until deadline: ContinuousClock.Instant = .now + .seconds(2)
  ) async throws -> [KeeperProgressiveFrame] {
    var buffer = [UInt8](repeating: 0, count: 16384)
    while ContinuousClock.now < deadline {
      try Task.checkCancellation()
      let count = PlatformC.read(handle.fileDescriptor, &buffer, buffer.count)
      if count == 0 {
        return []
      }
      if count > 0 {
        let frames = try decoder.append(Data(bytes: buffer, count: count))
        if !frames.isEmpty {
          return frames
        }
      } else if errno == EAGAIN {
        try await Task.sleep(for: .milliseconds(5))
      } else if errno != EINTR {
        throw KeeperScreen.Invalid.response
      }
    }
    return []
  }
}
