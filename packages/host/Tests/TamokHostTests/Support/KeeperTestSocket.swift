#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
@testable import TamokHost
import Testing

/// Short physical paths leave room for the session and socket names in sockaddr_un.
func keeperScratch() throws -> URL {
  #if os(macOS)
    let tmpRoot = "/private/tmp"
  #else
    let tmpRoot = "/tmp"
  #endif
  let url = URL(fileURLWithPath: "\(tmpRoot)/k-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(
    at: url,
    withIntermediateDirectories: false,
    attributes: [.posixPermissions: 0o700]
  )
  return url
}

private func keeperTestSocket(_ url: URL, listening: Bool) throws -> FileHandle {
  let fd = socket(AF_UNIX, PlatformSocket.stream, 0)
  try #require(fd >= 0)
  let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  try #require(fcntl(fd, F_SETFD, FD_CLOEXEC) == 0)
  var address = sockaddr_un()
  address.sun_family = sa_family_t(AF_UNIX)
  let bytes = Array(url.path.utf8)
  try #require(bytes.count < MemoryLayout.size(ofValue: address.sun_path))
  withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
  let result = withUnsafePointer(to: &address) { pointer in
    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      let size = socklen_t(MemoryLayout<sockaddr_un>.size)
      return listening ? bind(fd, $0, size) : connect(fd, $0, size)
    }
  }
  try #require(result == 0)
  if listening {
    try #require(chmod(url.path, 0o600) == 0 && listen(fd, 4) == 0)
  }
  return handle
}

func keeperListener(_ url: URL) throws -> FileHandle {
  try keeperTestSocket(url, listening: true)
}

/// Local controller for the disposable shell. The paired host only observes.
func keeperController(_ socket: URL, columns: UInt8, rows: UInt8) throws -> FileHandle {
  let handle = try keeperTestSocket(socket, listening: false)
  try handle.write(contentsOf: Data([1, 0x41, 0, 0, 1, 0x47, 0, 0, 1, 0x52, columns, rows]))
  return handle
}

func typeFixtureLine(_ line: String, into controller: FileHandle) throws {
  try controller.write(contentsOf: Data((line + "\n").utf8.flatMap { [1, 0x49, $0, 0] }))
}

func acceptKeeperTestPeer(_ listener: FileHandle) throws -> FileHandle {
  var ready = pollfd(fd: listener.fileDescriptor, events: Int16(POLLIN), revents: 0)
  try #require(poll(&ready, 1, 6000) == 1)
  let fd = accept(listener.fileDescriptor, nil, nil)
  try #require(fd >= 0)
  let peer = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  var timeout = timeval(tv_sec: 5, tv_usec: 0)
  try #require(setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout))) == 0)
  return peer
}
