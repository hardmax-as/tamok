#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import Synchronization
@testable import TamokHost
import Testing

/// Capped reads of session files: one open, a verified regular file, and reads that never pass their budget or
/// the size sampled on open, even when the file grows or its path is replaced in between.
@Suite(.timeLimit(.minutes(5)))
struct BoundedFileTests {
  @Test func readsStopAtTheSampledEndWhileTheFileGrows() throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appending(path: "rollout.jsonl").path
    let original = Self.lines(200, prefix: "before")
    let budget = 4096
    let cases: [(String, (any BoundedFileIO) -> Data?)] = [
      ("tail", { BoundedFile.tail(path, maxBytes: budget, io: $0) }),
      ("head", { BoundedFile.head(path, maxBytes: budget, io: $0) }),
      ("firstLine", { BoundedFile.firstLine(path, maxBytes: budget, io: $0) }),
      ("whole", { BoundedFile.whole(path, maxBytes: original.count, io: $0) }),
    ]
    for (name, read) in cases {
      try original.write(to: URL(fileURLWithPath: path))
      // Benign lines are appended right after the size was inspected.
      let io = RecordingFileIO { try? Self.append(Self.lines(20000, prefix: "after"), to: path) }
      let data = try #require(read(io), "\(name)")
      let limit = name == "whole" ? original.count : budget
      #expect(data.count <= limit, "\(name) returned \(data.count) bytes")
      #expect(io.requests.allSatisfy { $0 <= limit }, "\(name) asked for \(io.requests)")
      #expect(String(bytes: data, encoding: .utf8)?.contains("after") == false, "\(name) read past the sampled end")
      #expect(io.opens == [path])
    }
  }

  @Test func aReplacedPathIsNeverReopened() throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appending(path: "state.json").path
    let replacement = directory.appending(path: "replacement.json").path
    try Data(#"{"status":"original"}"#.utf8).write(to: URL(fileURLWithPath: path))
    try Data(#"{"status":"replaced, and longer than the original file"}"#.utf8)
      .write(to: URL(fileURLWithPath: replacement))
    let io = RecordingFileIO { _ = rename(replacement, path) }
    let data = try #require(BoundedFile.whole(path, maxBytes: 1024, io: io))
    #expect(String(bytes: data, encoding: .utf8) == #"{"status":"original"}"#)
    #expect(io.opens == [path], "the path is opened once")
    let replaced = try String(contentsOfFile: path, encoding: .utf8)
    #expect(replaced.contains("replaced"), "the path did change during the read")
  }

  @Test func onlyRegularFilesAreRead() throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fifo = directory.appending(path: "pipe.jsonl").path
    #expect(mkfifo(fifo, 0o600) == 0)
    #expect(BoundedFile.tail(fifo, maxBytes: 1024) == nil, "a FIFO neither blocks nor counts as a file")
    #expect(BoundedFile.whole(directory.path, maxBytes: 1024) == nil)
    #expect(BoundedFile.head(directory.appending(path: "missing").path, maxBytes: 1024) == nil)
  }

  @Test func oneDescriptorServesTheStatAndTheRead() throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appending(path: "rollout.jsonl").path
    let original = Self.lines(10, prefix: "line")
    try original.write(to: URL(fileURLWithPath: path))
    let io = RecordingFileIO { try? Self.append(Self.lines(10, prefix: "late"), to: path) }
    let read = BoundedFile.open(path, io: io) { file in (file.stat, file.tail(maxBytes: 1 << 20)) }
    #expect(read?.0.size == UInt64(original.count))
    #expect(read?.1 == original)
    #expect(io.opens == [path])
  }

  private static func lines(_ count: Int, prefix: String) -> Data {
    Data((0 ..< count).map { #"{"type":"\#(prefix)","n":\#($0)}"# + "\n" }.joined().utf8)
  }

  private static func append(_ data: Data, to path: String) throws {
    let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
    defer { try? handle.close() }
    try handle.seekToEnd()
    try handle.write(contentsOf: data)
  }
}

/// The real descriptor calls, recording each open and read request, with a hook right after `fstat`.
private final class RecordingFileIO: BoundedFileIO {
  private let system = SystemFileIO()
  private let afterInspection: @Sendable () -> Void
  private let log = Mutex<(opens: [String], requests: [Int])>(([], []))

  init(afterInspection: @escaping @Sendable () -> Void) {
    self.afterInspection = afterInspection
  }

  var opens: [String] {
    log.withLock(\.opens)
  }

  var requests: [Int] {
    log.withLock(\.requests)
  }

  func open(_ path: String) -> Int32 {
    log.withLock { $0.opens.append(path) }
    return system.open(path)
  }

  func fstat(_ descriptor: Int32) -> PlatformC.Stat? {
    defer { afterInspection() }
    return system.fstat(descriptor)
  }

  func pread(_ descriptor: Int32, _ buffer: UnsafeMutableRawBufferPointer, _ offset: off_t) -> Int {
    log.withLock { $0.requests.append(buffer.count) }
    return system.pread(descriptor, buffer, offset)
  }

  func close(_ descriptor: Int32) {
    system.close(descriptor)
  }
}
