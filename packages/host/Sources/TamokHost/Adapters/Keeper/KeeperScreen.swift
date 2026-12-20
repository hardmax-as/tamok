#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import Synchronization
import TamokProtocol

/// Read the bounded S frame. A one-shot preview must also reach EOF.
enum KeeperScreen {
  enum Invalid: Error { case response }

  /// Sent once to a notifying viewer when its grid changes after the last S reply.
  static let noticeFrame: [UInt8] = [1, 0x55, 0, 0]

  @concurrent
  static func read(_ handle: FileHandle, sessionID: String) async throws -> ScreenSnapshot {
    let grid = try await grid(handle, oneShot: true)
    guard let vt = String(data: grid.vt, encoding: .utf8) else { throw Invalid.response }
    return ScreenSnapshot(sessionId: sessionID, columns: grid.columns, rows: grid.rows, vt: vt, capturedAt: Date())
  }

  /// With `notices`, a U frame queued before the reply is skipped: the reply's grid is newer.
  @concurrent
  static func grid(
    _ handle: FileHandle,
    oneShot: Bool,
    notices: Bool = false,
    until deadline: ContinuousClock.Instant = .now + .seconds(2)
  ) async throws -> TerminalGrid {
    var packet = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    var frameLength: Int?
    while true {
      guard ContinuousClock.now < deadline else { throw Invalid.response }
      try Task.checkCancellation()
      let remaining = (frameLength ?? 8) - packet.count
      if !oneShot, frameLength == packet.count {
        break
      }
      let count = PlatformC.read(handle.fileDescriptor, &buffer, max(1, min(remaining, buffer.count)))
      if count < 0 {
        if errno == EINTR {
          continue
        }
        guard errno == EAGAIN else { throw Invalid.response }
        await waitForReadability(handle, until: deadline)
        continue
      }
      if count == 0 {
        guard oneShot, frameLength == packet.count else { throw Invalid.response }
        break
      }
      guard count <= remaining else { throw Invalid.response }
      packet.append(buffer, count: count)
      if frameLength == nil {
        packet = notices ? withoutLeadingNotices(packet) : packet
        frameLength = packet.count >= 8 ? try length(of: packet) : nil
      }
    }
    return TerminalGrid(columns: Int(packet[2]), rows: Int(packet[3]), vt: packet.dropFirst(8))
  }

  private static func withoutLeadingNotices(_ packet: Data) -> Data {
    var packet = packet
    while packet.count >= 4, packet.prefix(4).elementsEqual(noticeFrame) {
      packet = Data(packet.dropFirst(4))
    }
    return packet
  }

  /// Waits for the next change notice. False when the deadline passes first. The keeper writes each
  /// notice whole, so a cancelled or expired wait never leaves part of one behind.
  @concurrent
  static func notice(_ handle: FileHandle, until deadline: ContinuousClock.Instant) async throws -> Bool {
    var frame = [UInt8](repeating: 0, count: 4)
    while true {
      try Task.checkCancellation()
      let count = PlatformC.read(handle.fileDescriptor, &frame, frame.count)
      if count == frame.count {
        guard frame == noticeFrame else { throw Invalid.response }
        return true
      }
      guard count < 0 else { throw Invalid.response } // EOF or a split frame
      if errno == EINTR {
        continue
      }
      guard errno == EAGAIN else { throw Invalid.response }
      guard ContinuousClock.now < deadline else { return false }
      await waitForReadability(handle, until: deadline)
    }
  }

  #if canImport(Darwin)
    private static let readabilityQueue = DispatchQueue(label: "tamok.keeper.screen.kqueue", qos: .userInitiated)
  #endif

  static func waitForReadability(_ handle: FileHandle, until deadline: ContinuousClock.Instant) async {
    #if canImport(Darwin)
      let remaining = ContinuousClock.now.duration(to: deadline)
      guard remaining > .zero else { return }
      let parts = remaining.components
      let totalNanoseconds = parts.seconds * 1_000_000_000 + parts.attoseconds / 1_000_000_000
      let nanoseconds = max(1, Int(min(Int64(Int.max), totalNanoseconds)))
      let source = DispatchSource.makeReadSource(fileDescriptor: handle.fileDescriptor, queue: readabilityQueue)
      let timer = DispatchSource.makeTimerSource(queue: readabilityQueue)
      timer.schedule(deadline: .now() + .nanoseconds(nanoseconds))
      timer.setEventHandler { source.cancel() }
      defer {
        timer.cancel()
        withExtendedLifetime(handle) {}
      }
      await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
          source.setEventHandler { source.cancel() }
          // Dispatch has stopped monitoring the fd before the reader or its caller can reuse it.
          source.setCancelHandler { continuation.resume() }
          source.activate()
          timer.activate()
        }
      } onCancel: {
        source.cancel()
      }
    #else
      let fd = handle.fileDescriptor
      let cancelled = Mutex(false)
      defer { withExtendedLifetime(handle) {} }
      await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
          DispatchQueue.global(qos: .userInitiated).async {
            while !cancelled.withLock({ $0 }) {
              let left = deadline - ContinuousClock.now
              guard left > .zero else { break }
              let ms = left.components.seconds * 1000 + left.components.attoseconds / 1_000_000_000_000_000
              var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
              let rc = poll(&pfd, 1, Int32(min(max(ms, 1), 25)))
              if rc > 0 || (rc < 0 && errno != EINTR) {
                break
              }
            }
            continuation.resume()
          }
        }
      } onCancel: {
        cancelled.withLock { $0 = true }
      }
    #endif
  }

  private static func length(of header: Data) throws -> Int {
    guard header[0] == 1, header[1] == 0x53, (1 ... 160).contains(header[2]), (1 ... 64).contains(header[3])
    else { throw Invalid.response }
    let length = header[4 ..< 8].reduce(0) { $0 << 8 | Int($1) }
    guard length <= 65536 else { throw Invalid.response }
    return 8 + length
  }
}
