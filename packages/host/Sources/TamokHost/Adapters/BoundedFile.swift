#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol

/// Size-capped reads of untrusted session files (docs/CLAUDE.md, non-negotiable 3). Transcripts
/// reach hundreds of megabytes, so parsers only ever see a bounded head or tail.
///
/// Each read opens the path once, checks that the descriptor is a regular file and samples its size there.
/// Every read after that goes through the same descriptor, asks for at most its budget and stops at the
/// sampled end, so a file that grows, or a path that is replaced, between the check and the read cannot
/// hand a parser more than its budget or another file's bytes.
enum BoundedFile {
  struct Identity: Equatable {
    let device: dev_t
    let inode: ino_t
  }

  struct Stat: Equatable {
    let identity: Identity
    var size: UInt64
    var modified: Date

    init(_ info: PlatformC.Stat) {
      identity = Identity(device: info.st_dev, inode: info.st_ino)
      size = UInt64(max(info.st_size, 0))
      let mtime = PlatformStat.modifiedTimestamp(info)
      modified = Date(timeIntervalSince1970: TimeInterval(mtime.seconds) + TimeInterval(mtime.nanoseconds) / 1e9)
    }
  }

  /// One opened, verified regular file. Reads never pass the size sampled when it was opened.
  struct Opened {
    let stat: Stat
    fileprivate let descriptor: Int32
    fileprivate let io: any BoundedFileIO

    /// At most `count` bytes from `offset`, and never past the sampled end. Nil on a read error.
    func read(from offset: UInt64, count: Int) -> Data? {
      guard offset < stat.size, count > 0 else { return Data() }
      let wanted = Int(min(UInt64(count), stat.size - offset))
      var data = Data(count: wanted)
      var filled = 0
      let failed = data.withUnsafeMutableBytes { buffer -> Bool in
        while filled < wanted {
          let chunk = UnsafeMutableRawBufferPointer(rebasing: buffer[filled ..< wanted])
          let got = io.pread(descriptor, chunk, off_t(offset) + off_t(filled))
          if got < 0 {
            if errno == EINTR {
              continue
            }
            return true
          }
          if got == 0 {
            break
          }
          filled += got
        }
        return false
      }
      guard !failed else { return nil }
      data.count = filled
      return data
    }

    /// The last `maxBytes` before the sampled end, starting at a line boundary when the read did not start at 0.
    func tail(maxBytes: Int) -> Data? {
      let budget = UInt64(max(maxBytes, 0))
      let start = stat.size > budget ? stat.size - budget : 0
      guard var data = read(from: start, count: Int(stat.size - start)),
            UInt64(data.count) == stat.size - start else { return nil }
      if start > 0, let newline = data.firstIndex(of: UInt8(ascii: "\n")) {
        data = data.subdata(in: data.index(after: newline) ..< data.endIndex)
      }
      return data
    }

    /// The first `maxBytes`, cut back to the last complete line when the file is longer.
    func head(maxBytes: Int) -> Data? {
      guard let data = read(from: 0, count: maxBytes) else { return nil }
      if data.count == maxBytes, let newline = data.lastIndex(of: UInt8(ascii: "\n")) {
        return data.subdata(in: data.startIndex ..< newline)
      }
      return data
    }

    /// The first line, or nil when it is longer than `maxBytes`.
    func firstLine(maxBytes: Int) -> Data? {
      guard let data = read(from: 0, count: maxBytes) else { return nil }
      if let newline = data.firstIndex(of: UInt8(ascii: "\n")) {
        return data.subdata(in: data.startIndex ..< newline)
      }
      return data.count < maxBytes ? data : nil
    }

    /// The whole file when its sampled size is at most `maxBytes`, else nil.
    func whole(maxBytes: Int) -> Data? {
      guard stat.size <= UInt64(max(maxBytes, 0)) else { return nil }
      return read(from: 0, count: Int(stat.size))
    }
  }

  /// Opens `path` once and hands `body` the verified regular file; nil when it cannot be opened or is not
  /// a regular file. The descriptor is closed when `body` returns.
  static func open<T>(_ path: String, io: any BoundedFileIO = SystemFileIO(), _ body: (Opened) -> T?) -> T? {
    let descriptor = io.open(path)
    guard descriptor >= 0 else { return nil }
    defer { io.close(descriptor) }
    guard let info = io.fstat(descriptor), info.st_mode & S_IFMT == S_IFREG else { return nil }
    return body(Opened(stat: Stat(info), descriptor: descriptor, io: io))
  }

  /// Resolve every archive component below the trusted home through its open parent.
  static func open<T>(beneath home: URL, file: URL, _ body: (Opened) -> T?) -> T? {
    let prefix = home.path.hasSuffix("/") ? home.path : home.path + "/"
    guard file.path.hasPrefix(prefix) else { return nil }
    var parts = file.path.dropFirst(prefix.count).split(separator: "/")
    guard let name = parts.popLast(), !([name] + parts).contains(where: { $0 == "." || $0 == ".." }) else { return nil }
    let flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_DIRECTORY
    var parent = PlatformC.open(home.path, flags)
    guard parent >= 0 else { return nil }
    defer { PlatformC.close(parent) }
    for component in parts {
      let next = openat(parent, String(component), flags)
      guard next >= 0 else { return nil }
      PlatformC.close(parent)
      parent = next
    }
    let fd = openat(parent, String(name), O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    defer { PlatformC.close(fd) }
    let io = SystemFileIO()
    guard let info = io.fstat(fd), info.st_mode & S_IFMT == S_IFREG else { return nil }
    return body(Opened(stat: Stat(info), descriptor: fd, io: io))
  }

  /// Size and modification time of whatever `path` names now, for cache keys. Reads use `open`.
  static func stat(_ path: String) -> Stat? {
    statFollowingLinks(path).map(Stat.init)
  }

  /// The last `maxBytes` of a file, starting at a line boundary when the read did not start at 0.
  static func tail(_ path: String, maxBytes: Int, io: any BoundedFileIO = SystemFileIO()) -> Data? {
    open(path, io: io) { $0.tail(maxBytes: maxBytes) }
  }

  /// The first `maxBytes` of a file, cut back to the last complete line when the file is longer.
  static func head(_ path: String, maxBytes: Int, io: any BoundedFileIO = SystemFileIO()) -> Data? {
    open(path, io: io) { $0.head(maxBytes: maxBytes) }
  }

  /// The first line of a file, or nil when it is longer than `maxBytes`.
  static func firstLine(_ path: String, maxBytes: Int, io: any BoundedFileIO = SystemFileIO()) -> Data? {
    open(path, io: io) { $0.firstLine(maxBytes: maxBytes) }
  }

  /// Whole file when it is at most `maxBytes`, else nil.
  static func whole(_ path: String, maxBytes: Int, io: any BoundedFileIO = SystemFileIO()) -> Data? {
    open(path, io: io) { $0.whole(maxBytes: maxBytes) }
  }
}

/// `stat(2)` at file scope, where the name is the C function rather than `BoundedFile.stat`.
private func statFollowingLinks(_ path: String) -> PlatformC.Stat? {
  var info = PlatformC.Stat()
  return stat(path, &info) == 0 ? info : nil
}

/// The descriptor calls behind `BoundedFile`. Tests substitute a file that changes between the calls.
protocol BoundedFileIO: Sendable {
  /// A read-only descriptor for `path`, or -1.
  func open(_ path: String) -> Int32
  func fstat(_ descriptor: Int32) -> PlatformC.Stat?
  func pread(_ descriptor: Int32, _ buffer: UnsafeMutableRawBufferPointer, _ offset: off_t) -> Int
  func close(_ descriptor: Int32)
}

struct SystemFileIO: BoundedFileIO {
  var followLinks = true

  func open(_ path: String) -> Int32 {
    // Non-blocking, so a FIFO put in a file's place cannot hang the open; it fails the regular-file check.
    PlatformC.open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | (followLinks ? 0 : O_NOFOLLOW))
  }

  func fstat(_ descriptor: Int32) -> PlatformC.Stat? {
    var info = PlatformC.Stat()
    return PlatformC.fstat(descriptor, &info) == 0 ? info : nil
  }

  func pread(_ descriptor: Int32, _ buffer: UnsafeMutableRawBufferPointer, _ offset: off_t) -> Int {
    PlatformC.pread(descriptor, buffer.baseAddress, buffer.count, offset)
  }

  func close(_ descriptor: Int32) {
    _ = PlatformC.close(descriptor)
  }
}

/// JSON Lines helpers. Lines longer than `maxLineBytes` are skipped, not parsed.
enum JSONLines {
  static func objects(_ data: Data, maxLineBytes: Int = 2 * 1024 * 1024) -> [[String: Any]] {
    var result: [[String: Any]] = []
    for line in data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true) {
      guard line.count <= maxLineBytes,
            let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any]
      else { continue }
      result.append(object)
    }
    return result
  }

  static func object(_ data: Data) -> [String: Any]? {
    try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  }
}

enum ISODate {
  /// Parses `2026-11-27T10:00:00.123Z` and `2026-11-27T10:00:00Z`.
  static func parse(_ value: Any?) -> Date? {
    guard let text = value as? String else { return nil }
    if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
      return date
    }
    return try? Date(text, strategy: Date.ISO8601FormatStyle())
  }

  /// Milliseconds since 1970 (Claude's `startedAt`, `updatedAt`).
  static func fromMilliseconds(_ value: Any?) -> Date? {
    guard let number = value as? NSNumber else { return nil }
    return Date(timeIntervalSince1970: number.doubleValue / 1000)
  }
}

extension String {
  /// Collapses whitespace runs to one space and caps the length, for previews and titles.
  func oneLine(limit: Int) -> String {
    let collapsed = split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return WireLimits.truncate(collapsed, to: limit)
  }
}
