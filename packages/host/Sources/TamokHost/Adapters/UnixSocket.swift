#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation

/// Read-only checks on Unix domain sockets, used to tell a running server from a stale socket file without
/// running the tool (a tool's CLI may start a server as a side effect; a bare `connect` cannot).
public enum UnixSocket {
  static func peerToken(_ handle: FileHandle) -> Data? {
    PlatformSocket.peerToken(handle.fileDescriptor)
  }

  /// True when `path` is a socket file (no connection is made).
  public static func isSocketFile(_ path: String) -> Bool {
    var info = stat()
    return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFSOCK
  }

  /// True when something accepts connections on `path`. Connects and closes at once; sends nothing.
  public static func isListening(_ path: String) -> Bool {
    guard isSocketFile(path) else { return false }
    let fd = PlatformC.socket(AF_UNIX, PlatformSocket.stream, 0)
    guard fd >= 0 else { return false }
    defer { PlatformC.close(fd) }
    return PlatformSocket.connectUnix(fd, path: path) == 0
  }

  /// Socket files directly inside `directory` that accept connections, sorted by path. At most `limit`.
  public static func listening(in directory: String, limit: Int = 32) -> [String] {
    let names = DiscoveryCoverage.names(in: directory)
    let entries = DiscoveryCoverage.bounded(names.sorted(), to: 256)
      .map { (directory as NSString).appendingPathComponent($0) }
      .filter(isListening)
    return Array(DiscoveryCoverage.bounded(entries, to: limit))
  }
}
