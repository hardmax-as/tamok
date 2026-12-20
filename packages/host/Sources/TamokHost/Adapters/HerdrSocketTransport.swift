#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol

/// One NDJSON request/response with a herdr server. Tests use a fake; the real one is a Unix socket.
public protocol HerdrTransport: Sendable {
  /// False when no server is running (no socket). Discovery then returns no sessions without
  /// running anything that could start a server.
  func isAvailable() -> Bool
  func request(_ line: Data) async throws -> Data
}

public enum HerdrError: Error, Equatable, Sendable {
  case unavailable
  case server(code: String)
  case malformedResponse
}

/// herdr's socket API (protocol 22, herdr 0.9.5): newline-delimited JSON over
/// `$HERDR_SOCKET_PATH` or `~/.config/herdr/herdr.sock`. One connection per request.
public struct HerdrSocketTransport: HerdrTransport {
  public var socketPath: String
  public var timeoutSeconds: Int
  public var maxResponseBytes: Int

  public init(socketPath: String = HerdrSocketTransport.defaultSocketPath(), timeoutSeconds: Int = 5) {
    self.socketPath = socketPath
    self.timeoutSeconds = timeoutSeconds
    maxResponseBytes = WireLimits.maxScreenBytes * 8
  }

  public static func defaultSocketPath() -> String {
    if let path = ProcessInfo.processInfo.environment["HERDR_SOCKET_PATH"], !path.isEmpty {
      return path
    }
    return FileManager.default.homeDirectoryForCurrentUser.appending(path: ".config/herdr/herdr.sock").path
  }

  public func isAvailable() -> Bool {
    UnixSocket.isSocketFile(socketPath)
  }

  public func request(_ line: Data) async throws -> Data {
    let path = socketPath
    let timeout = timeoutSeconds
    let limit = maxResponseBytes
    return try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(with: Result { try Self.roundTrip(path: path, line: line, timeout: timeout, limit: limit) })
      }
    }
  }

  private static func roundTrip(path: String, line: Data, timeout: Int, limit: Int) throws -> Data {
    let fd = socket(AF_UNIX, PlatformSocket.stream, 0)
    guard fd >= 0 else { throw HerdrError.unavailable }
    defer { close(fd) }
    var time = timeval(tv_sec: timeout, tv_usec: 0)
    let timeSize = socklen_t(MemoryLayout<timeval>.size)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &time, timeSize)
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &time, timeSize)
    _ = PlatformSocket.disableSigpipe(fd)
    guard PlatformSocket.connectUnix(fd, path: path) == 0 else { throw HerdrError.unavailable }

    var payload = line
    payload.append(UInt8(ascii: "\n"))
    let written = payload.withUnsafeBytes { raw in
      send(fd, raw.baseAddress, raw.count, PlatformSocket.sendNoSignalFlags)
    }
    guard written == payload.count else { throw HerdrError.unavailable }

    var response = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while response.count < limit {
      let count = read(fd, &buffer, buffer.count)
      guard count > 0 else { break }
      response.append(contentsOf: buffer[0 ..< count])
      if let newline = response.firstIndex(of: UInt8(ascii: "\n")) {
        return response.subdata(in: response.startIndex ..< newline)
      }
    }
    guard !response.isEmpty, response.count < limit else { throw HerdrError.malformedResponse }
    return response
  }
}
