#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import Synchronization

/// Reads one pipe into a `CappedBuffer` off the cooperative pool, so a chatty child never
/// blocks on a full pipe even after the cap is reached. `onEnd` runs once, at EOF.
final class PipeCollector: Sendable {
  let pipe = Pipe()
  let buffer: CappedBuffer
  private let end = Mutex<(@Sendable () -> Void)?>(nil)
  #if os(Linux)
    private let stopped = Mutex(false)
  #endif

  /// Set before the child launches.
  var onEnd: (@Sendable () -> Void)? {
    get { end.withLock { $0 } }
    set { end.withLock { $0 = newValue } }
  }

  init(limit: Int) {
    buffer = CappedBuffer(limit: limit)
    #if os(Linux)
      let readHandle = pipe.fileHandleForReading
      let fd = readHandle.fileDescriptor
      _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
      Thread.detachNewThread { [self] in
        drainLinuxPipe(fd: fd, readHandle: readHandle)
      }
    #else
      // The handler and this collector hold each other until EOF or `stop()` clears the handler.
      pipe.fileHandleForReading.readabilityHandler = { [self] handle in
        let chunk = handle.availableData
        if chunk.isEmpty {
          handle.readabilityHandler = nil
          buffer.markEnded()
          takeOnEnd()?()
        } else {
          buffer.append(chunk)
        }
      }
    #endif
  }

  #if os(Linux)
    private func drainLinuxPipe(fd: Int32, readHandle: FileHandle) {
      defer { try? readHandle.close() }
      var chunk = [UInt8](repeating: 0, count: 16384)
      while !stopped.withLock({ $0 }) {
        let count = PlatformC.read(fd, &chunk, chunk.count)
        if count > 0 {
          buffer.append(Data(chunk[0 ..< count]))
          continue
        }
        if count < 0, errno == EINTR {
          continue
        }
        if count < 0, errno == EAGAIN || errno == EWOULDBLOCK {
          var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
          _ = poll(&pfd, 1, 20)
          continue
        }
        buffer.markEnded()
        takeOnEnd()?()
        return
      }
    }
  #endif

  private func takeOnEnd() -> (@Sendable () -> Void)? {
    end.withLock { callback in
      defer { callback = nil }
      return callback
    }
  }

  func stop() {
    #if os(Linux)
      stopped.withLock { $0 = true }
      try? pipe.fileHandleForWriting.close()
    #else
      pipe.fileHandleForReading.readabilityHandler = nil
    #endif
    end.withLock { $0 = nil }
  }
}

/// Decodes UTF-8, replacing invalid or cut-off sequences (outputs are capped mid-stream).
func lossyUTF8(_ data: Data) -> String {
  // swiftlint:disable:next optional_data_string_conversion
  String(decoding: data, as: UTF8.self)
}

extension CommandResult {
  /// The result from one snapshot of each pipe. Output still open (stdout short of EOF) counts as truncated.
  init(status: Int32, stdout: CappedBuffer.Snapshot, stderr: CappedBuffer.Snapshot) {
    self.init(
      status: status, stdout: stdout.data, stderr: stderr.data,
      truncated: stdout.truncated || stderr.truncated || !stdout.ended
    )
  }
}

/// Thread-safe byte buffer that keeps at most `limit` bytes, records whether it dropped any, and whether its pipe
/// reached EOF. All three change and are read under one lock.
final class CappedBuffer: Sendable {
  struct Snapshot: Equatable {
    var data = Data()
    var truncated = false
    /// EOF was reached: `data` holds everything the pipe carried, up to the cap.
    var ended = false
  }

  private let state = Mutex(Snapshot())
  private let limit: Int
  /// Tests only: runs inside `snapshot()` while it holds the lock, to deliver bytes and EOF mid-snapshot.
  private let duringSnapshot: (@Sendable () -> Void)?

  init(limit: Int, duringSnapshot: (@Sendable () -> Void)? = nil) {
    self.limit = limit
    self.duringSnapshot = duringSnapshot
  }

  func append(_ chunk: Data) {
    state.withLock { state in
      let room = limit - state.data.count
      if room <= 0 {
        state.truncated = true
      } else if chunk.count > room {
        state.data.append(chunk.prefix(room))
        state.truncated = true
      } else {
        state.data.append(chunk)
      }
    }
  }

  func markEnded() {
    state.withLock { $0.ended = true }
  }

  func snapshot() -> Snapshot {
    state.withLock { state in
      duringSnapshot?()
      return state
    }
  }

  var data: Data {
    snapshot().data
  }

  var truncated: Bool {
    snapshot().truncated
  }
}
