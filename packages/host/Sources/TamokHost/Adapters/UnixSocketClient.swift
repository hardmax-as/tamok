#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Dispatch
import Foundation

/// One request over a Unix domain socket per connection, for tools whose API is a local socket (kitty remote
/// control, cmux). Blocking I/O on a global queue, with send and receive timeouts and a reply size cap.
public enum UnixSocketClient {
  public enum Failure: Error, Equatable, Sendable {
    /// No socket, nothing listening, or the write failed.
    case unavailable
    /// The reply was empty, too large, or ended before its terminator.
    case malformedReply
    /// No reply arrived before the receive timeout.
    case timedOut
  }

  /// Connects to `path`, writes `request`, and reads until the reply ends with `terminator`. With a nil
  /// `terminator` no reply is read (the tool sends none) and an empty `Data` is returned.
  public static func roundTrip(
    path: String,
    request: Data,
    terminator: Data?,
    timeoutSeconds: Int = 5,
    limit: Int = 8 * 1024 * 1024
  ) async throws -> Data {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(with: Result {
          try blockingRoundTrip(
            path: path, request: request, terminator: terminator, timeout: timeoutSeconds, limit: limit
          )
        })
      }
    }
  }

  private static func blockingRoundTrip(
    path: String, request: Data, terminator: Data?, timeout: Int, limit: Int
  ) throws -> Data {
    let fd = socket(AF_UNIX, PlatformSocket.stream, 0)
    guard fd >= 0 else { throw Failure.unavailable }
    defer { close(fd) }
    var time = timeval(tv_sec: timeout, tv_usec: 0)
    let timeSize = socklen_t(MemoryLayout<timeval>.size)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &time, timeSize)
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &time, timeSize)
    _ = PlatformSocket.disableSigpipe(fd)
    try connect(fd, path: path)

    var offset = 0
    while offset < request.count {
      let written = request.withUnsafeBytes { raw in
        PlatformSocket.sendNoSignal(fd, raw.baseAddress?.advanced(by: offset), raw.count - offset)
      }
      if written < 0, errno == EINTR {
        continue
      }
      guard written > 0 else { throw Failure.unavailable }
      offset += written
    }
    guard let terminator else { return Data() }

    var reply = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while reply.count <= limit {
      let count = read(fd, &buffer, buffer.count)
      guard count > 0 else { break }
      reply.append(contentsOf: buffer[0 ..< count])
      if reply.count >= terminator.count, reply.suffix(terminator.count) == terminator {
        return reply.prefix(reply.count - terminator.count)
      }
    }
    guard !reply.isEmpty, reply.count <= limit else { throw Failure.malformedReply }
    // The peer closed without the terminator (cmux answers a refused client with one plain line).
    return reply
  }

  static func connect(_ fd: Int32, path: String) throws {
    guard PlatformSocket.connectUnix(fd, path: path) == 0 else { throw Failure.unavailable }
  }
}
