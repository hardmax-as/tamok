import Darwin
import Foundation
import Synchronization

/// Direct in-process Unix-socket client for a local Tamok Rosta keeper (`keeper.v1`).
/// Replaces the per-tab `tamok-host rosta attach` child process and its extra PTY with one shared kqueue.
final nonisolated class LocalRostaTransport: Sendable {
  /// One shared serial I/O queue multiplexes every direct Rosta tab on a single kqueue with zero idle wakeups.
  static let ioQueue = DispatchQueue(label: "com.hardmax.tamok.rosta-io", qos: .userInteractive)
  static let maxPendingWriteBytes = 256 * 1024

  static let maxColumns: UInt16 = 500
  static let maxRows: UInt16 = 200
  static let legacyMaxColumns: UInt8 = 160
  static let legacyMaxRows: UInt8 = 64

  enum Phase {
    case handshaking
    case attached
    case closed
  }

  /// Why an attached stream ended.
  enum Disconnect: Equatable {
    /// The keeper or the socket dropped the viewer, such as one that fell a full output queue behind.
    case dropped
    /// Another viewer holds keyboard or size control.
    case busy
    /// `rosta detach` released the controller on purpose: the stream ended with `releasedTrailer`.
    case released
    /// Input waiting for the keeper passed `maxPendingWriteBytes` and was dropped, as when the program reads none.
    case inputOverflow
  }

  /// keeper.zig `released_trailer`: an OSC that terminals ignore, sent right before the keeper closes a terminal
  /// attach that `rosta detach` released.
  static let releasedTrailer = Array("\u{1B}]7502;released\u{07}".utf8)

  enum ReadStep {
    case stream([UInt8])
    case needMore
    case granted(initial: [UInt8], resize: (UInt16, UInt16)?, wide: Bool, input: [UInt8])
    case busy
    case refused
  }

  struct IOState {
    var fd: Int32 = -1
    var phase: Phase = .handshaking
    var receipt: [UInt8] = []
    var pendingWrites: [UInt8] = []
    var writeOffset = 0
    var readSource: DispatchSourceRead?
    var writeSource: DispatchSourceWrite?
    var writeSourceResumed = false
    var lastCols: UInt16 = 0
    var lastRows: UInt16 = 0
    var queuedInput: [UInt8] = []
    var queuedSize: (UInt16, UInt16)?
    var usingWideProtocol = true
    var fallbackAttempted = false
    var active = false
    /// The stream's last bytes, as many as `releasedTrailer` has.
    var tail: [UInt8] = []
    var inputOverflowed = false
  }

  let socketPath: String
  let expectedIdentity: SocketIdentity
  let onOutput: @MainActor @Sendable ([UInt8]) -> Void
  let onRefused: @MainActor @Sendable () -> Void
  let onDisconnect: @MainActor @Sendable (Disconnect) -> Void
  let io = Mutex(IOState())

  var isActive: Bool {
    io.withLock { state in state.active }
  }

  init(
    socketPath: String,
    expectedIdentity: SocketIdentity,
    onOutput: @escaping @MainActor @Sendable ([UInt8]) -> Void,
    onRefused: @escaping @MainActor @Sendable () -> Void,
    onDisconnect: @escaping @MainActor @Sendable (Disconnect) -> Void
  ) {
    self.socketPath = socketPath
    self.expectedIdentity = expectedIdentity
    self.onOutput = onOutput
    self.onRefused = onRefused
    self.onDisconnect = onDisconnect
  }

  /// Connects after `delay`. Input sent meanwhile waits with the handshake's and arrives after the grant.
  func start(columns: Int, rows: Int, after delay: Duration = .zero) {
    let cols = Self.clampColumns(columns)
    let rows = Self.clampRows(rows)
    io.withLock { state in state.active = true }
    let nanoseconds = Int(delay.components.seconds) * 1_000_000_000 + Int(delay.components.attoseconds / 1_000_000_000)
    Self.ioQueue.asyncAfter(deadline: .now() + .nanoseconds(nanoseconds)) { [self] in
      connectOnQueue(cols: cols, rows: rows)
    }
  }

  func send(_ bytes: [UInt8]) {
    guard !bytes.isEmpty else { return }
    Self.ioQueue.async { [self] in
      let ready: Bool? = io.withLock { state in
        guard state.phase != .closed else { return false }
        if state.phase == .handshaking {
          guard state.queuedInput.count + bytes.count <= Self.maxPendingWriteBytes / 4 else {
            state.inputOverflowed = true
            return nil
          }
          state.queuedInput.append(contentsOf: bytes)
          return false
        }
        return true
      }
      switch ready {
      case true: sendInputFramesOnQueue(bytes)
      case nil: finishOnQueue(refused: false, busy: false)
      default: break
      }
    }
  }

  func resize(columns: Int, rows: Int) {
    let cols = Self.clampColumns(columns)
    let rows = Self.clampRows(rows)
    Self.ioQueue.async { [self] in
      let frame: [UInt8]? = io.withLock { state in
        guard state.phase != .closed else { return nil }
        if state.phase == .handshaking {
          state.queuedSize = (cols, rows)
          return nil
        }
        let effCols = state.usingWideProtocol ? cols : min(cols, UInt16(Self.legacyMaxColumns))
        let effRows = state.usingWideProtocol ? rows : min(rows, UInt16(Self.legacyMaxRows))
        guard effCols != state.lastCols || effRows != state.lastRows else { return nil }
        state.lastCols = effCols
        state.lastRows = effRows
        return Self.resizeFrame(columns: effCols, rows: effRows, wide: state.usingWideProtocol)
      }
      guard let frame else { return }
      guard SocketIdentity(socketPath) == expectedIdentity else {
        finishOnQueue(refused: false, busy: false)
        return
      }
      enqueueWriteOnQueue(frame)
    }
  }

  func close() {
    io.withLock { state in state.active = false }
    Self.ioQueue.async { [self] in closeOnQueue() }
  }
}

nonisolated extension LocalRostaTransport {
  static func clampColumns(_ columns: Int) -> UInt16 {
    UInt16(min(max(columns, 1), Int(maxColumns)))
  }

  static func clampRows(_ rows: Int) -> UInt16 {
    UInt16(min(max(rows, 1), Int(maxRows)))
  }

  static func attachFrame(columns: UInt16, rows: UInt16, wide: Bool) -> [UInt8] {
    if wide {
      let cols = min(max(columns, 1), maxColumns)
      let rows = min(max(rows, 1), maxRows)
      return [1, 0x4E, 0, 0, UInt8(cols >> 8), UInt8(cols & 0xFF), UInt8(rows >> 8), UInt8(rows & 0xFF)]
    }
    return [
      1,
      0x4C,
      UInt8(min(max(columns, 1), UInt16(legacyMaxColumns))),
      UInt8(min(max(rows, 1), UInt16(legacyMaxRows))),
    ]
  }

  static func resizeFrame(columns: UInt16, rows: UInt16, wide: Bool) -> [UInt8] {
    if wide {
      let cols = min(max(columns, 1), maxColumns)
      let rows = min(max(rows, 1), maxRows)
      return [1, 0x51, 0, 0, UInt8(cols >> 8), UInt8(cols & 0xFF), UInt8(rows >> 8), UInt8(rows & 0xFF)]
    }
    return [
      1,
      0x52,
      UInt8(min(max(columns, 1), UInt16(legacyMaxColumns))),
      UInt8(min(max(rows, 1), UInt16(legacyMaxRows))),
    ]
  }

  func connectOnQueue(cols: UInt16, rows: UInt16) {
    guard io.withLock({ state in state.phase == .handshaking }) else { return }
    guard SocketIdentity(socketPath) == expectedIdentity,
          let descriptor = Self.openUnixSocket(path: socketPath)
    else {
      finishOnQueue(refused: true, busy: false)
      return
    }
    let reader = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: Self.ioQueue)
    reader.setEventHandler { [weak self] in self?.handleReadableOnQueue() }
    reader.setCancelHandler { Darwin.close(descriptor) }

    let writer = DispatchSource.makeWriteSource(fileDescriptor: descriptor, queue: Self.ioQueue)
    writer.setEventHandler { [weak self] in self?.flushWritesOnQueue() }
    writer.setCancelHandler { reader.cancel() }

    let frame: [UInt8]? = io.withLock { state in
      guard state.phase == .handshaking else { return nil }
      let effCols = state.usingWideProtocol ? cols : min(cols, UInt16(Self.legacyMaxColumns))
      let effRows = state.usingWideProtocol ? rows : min(rows, UInt16(Self.legacyMaxRows))
      state.fd = descriptor
      state.lastCols = effCols
      state.lastRows = effRows
      state.readSource = reader
      state.writeSource = writer
      return Self.attachFrame(columns: effCols, rows: effRows, wide: state.usingWideProtocol)
    }
    guard let frame else {
      writer.resume()
      writer.cancel()
      return
    }
    reader.resume()
    enqueueWriteOnQueue(frame)
    Self.ioQueue.asyncAfter(deadline: .now() + .milliseconds(1000)) { [weak self] in
      guard let self, io.withLock({ state in state.phase == .handshaking && state.fd == descriptor }) else { return }
      finishOnQueue(refused: true, busy: false)
    }
  }

  func handleReadableOnQueue() {
    let descriptor = io.withLock { state in state.phase == .closed ? Int32(-1) : state.fd }
    guard descriptor >= 0 else { return }
    var buffer = [UInt8](repeating: 0, count: 16384)
    // At most 8 reads per event, so one flooding tab cannot hold the queue every tab shares.
    for _ in 0 ..< 8 {
      let phase = io.withLock { state in state.phase }
      guard phase != .closed else { return }
      let count = Darwin.read(descriptor, &buffer, buffer.count)
      if count > 0 {
        consumeReadBytesOnQueue(Array(buffer[0 ..< count]))
      } else if count == 0 {
        finishOnQueue(refused: phase == .handshaking, busy: false)
        return
      } else if errno == EAGAIN || errno == EINTR {
        return
      } else {
        finishOnQueue(refused: phase == .handshaking, busy: false)
        return
      }
    }
  }

  func consumeReadBytesOnQueue(_ chunk: [UInt8]) {
    let step: ReadStep = io.withLock { state in
      if state.phase == .attached {
        Self.keepTail(&state.tail, of: chunk[...])
        return .stream(chunk)
      }
      let take = min(max(0, 4 - state.receipt.count), chunk.count)
      state.receipt.append(contentsOf: chunk[0 ..< take])
      guard state.receipt.count == 4 else { return .needMore }
      let tail = take < chunk.count ? Array(chunk[take...]) : []
      if state.receipt == [1, 0x47, 0, 0] {
        return Self.transitionToAttached(&state, tail: tail)
      }
      return state.receipt == [1, 0x42, 0, 0] ? .busy : .refused
    }
    dispatchReadStepOnQueue(step)
  }

  /// Keeps the stream's last `releasedTrailer.count` bytes without copying the whole chunk.
  static func keepTail(_ tail: inout [UInt8], of bytes: ArraySlice<UInt8>) {
    let count = releasedTrailer.count
    tail.append(contentsOf: bytes.suffix(count))
    if tail.count > count {
      tail.removeFirst(tail.count - count)
    }
  }

  private static func transitionToAttached(_ state: inout IOState, tail: [UInt8]) -> ReadStep {
    state.phase = .attached
    keepTail(&state.tail, of: tail[...])
    var initial = Array("\u{1B}[2J\u{1B}[H".utf8)
    initial.append(contentsOf: tail)
    var pendingResize: (UInt16, UInt16)?
    if let (cols, rows) = state.queuedSize {
      state.queuedSize = nil
      let effCols = state.usingWideProtocol ? cols : min(cols, UInt16(Self.legacyMaxColumns))
      let effRows = state.usingWideProtocol ? rows : min(rows, UInt16(Self.legacyMaxRows))
      if effCols != state.lastCols || effRows != state.lastRows {
        state.lastCols = effCols
        state.lastRows = effRows
        pendingResize = (effCols, effRows)
      }
    }
    let pendingInput = state.queuedInput
    state.queuedInput.removeAll(keepingCapacity: false)
    return .granted(initial: initial, resize: pendingResize, wide: state.usingWideProtocol, input: pendingInput)
  }

  func dispatchReadStepOnQueue(_ step: ReadStep) {
    switch step {
    case .needMore:
      return
    case let .stream(bytes):
      let callback = onOutput
      DispatchQueue.main.async { callback(bytes) }
    case let .granted(initial, pendingResize, wide, pendingInput):
      let callback = onOutput
      DispatchQueue.main.async { callback(initial) }
      if let (cols, rows) = pendingResize {
        enqueueWriteOnQueue(Self.resizeFrame(columns: cols, rows: rows, wide: wide))
      }
      if !pendingInput.isEmpty {
        sendInputFramesOnQueue(pendingInput)
      }
    case .busy:
      finishOnQueue(refused: false, busy: true)
    case .refused:
      finishOnQueue(refused: true, busy: false)
    }
  }
}
