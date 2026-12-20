#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation

/// File helpers for the host's private data: directory 0700, files 0600, atomic replace.
enum SecureFile {
  struct IOError: Error, Equatable {
    let operation: String
    let code: Int32
  }

  static func ensureDirectory(_ url: URL) throws {
    try FileManager.default.createDirectory(
      at: url,
      withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )
  }

  /// Writes `data` to a temporary 0600 file in the same directory, then renames it over `url`.
  static func write(_ data: Data, to url: URL) throws {
    try ensureDirectory(url.deletingLastPathComponent())
    let temp = url.deletingLastPathComponent()
      .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
    guard FileManager.default.createFile(
      atPath: temp.path,
      contents: data,
      attributes: [.posixPermissions: 0o600]
    ) else {
      throw IOError(operation: "create", code: errno)
    }
    guard rename(temp.path, url.path) == 0 else {
      let code = errno
      unlink(temp.path)
      throw IOError(operation: "rename", code: code)
    }
  }

  /// Appends one line to `url`, creating it with mode 0600. One `write(2)` with O_APPEND per line; `sync`
  /// also waits for `fsync(2)`.
  static func appendLine(_ line: Data, to url: URL, sync: Bool = false) throws {
    try ensureDirectory(url.deletingLastPathComponent())
    let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw IOError(operation: "open", code: errno) }
    defer { close(fd) }
    var bytes = line
    bytes.append(0x0A)
    let written = bytes.withUnsafeBytes { buffer in
      PlatformC.write(fd, buffer.baseAddress, buffer.count)
    }
    guard written == bytes.count else { throw IOError(operation: "write", code: errno) }
    if sync, fsync(fd) != 0 {
      throw IOError(operation: "fsync", code: errno)
    }
  }

  static func permissions(of url: URL) -> Int? {
    (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
  }
}
