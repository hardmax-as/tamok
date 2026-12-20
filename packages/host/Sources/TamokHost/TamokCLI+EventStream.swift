#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation

/// Incremental HTTP/1.1 reader for `/cli/events` supporting chunked and unchunked NDJSON with poll-based cancellation.
struct CLIEventStreamReader {
  let fd: Int32
  let shouldStop: () -> Bool
  private var rawBuffer = Data()
  private var eof = false

  struct Head {
    let status: Int
    let chunked: Bool
  }

  init(fd: Int32, shouldStop: @escaping () -> Bool) {
    self.fd = fd
    self.shouldStop = shouldStop
  }

  mutating func readHeaders() throws -> Head? {
    let delimiter = Data("\r\n\r\n".utf8)
    while rawBuffer.range(of: delimiter) == nil {
      guard rawBuffer.count <= TamokCLI.Client.maxHeaderBytes else { throw UnixSocketClient.Failure.malformedReply }
      guard try fill() else {
        if shouldStop() {
          return nil
        }
        throw UnixSocketClient.Failure.malformedReply
      }
    }
    guard let split = rawBuffer.range(of: delimiter),
          let text = String(data: rawBuffer[..<split.lowerBound], encoding: .utf8)
    else { throw UnixSocketClient.Failure.malformedReply }
    rawBuffer.removeSubrange(..<split.upperBound)
    let lines = text.split(separator: "\r\n", omittingEmptySubsequences: false)
    guard let status = lines.first?.split(separator: " ").dropFirst().first.flatMap({ Int($0) }) else {
      throw UnixSocketClient.Failure.malformedReply
    }
    let chunked = lines.dropFirst().contains {
      let lower = $0.lowercased()
      return lower.hasPrefix("transfer-encoding:") && lower.contains("chunked")
    }
    return Head(status: status, chunked: chunked)
  }

  mutating func readRemainingBody(chunked: Bool) throws -> Data {
    var out = Data()
    try streamBytes(chunked: chunked) {
      guard out.count + $0.count <= HookLimits.maxBodyBytes else { throw UnixSocketClient.Failure.malformedReply }
      out.append($0)
      return true
    }
    return out
  }

  mutating func streamLines(chunked: Bool, limit: Int?, onLine: (String) -> Void) throws {
    let stop = shouldStop
    var lineBuffer = Data()
    var count = 0
    try streamBytes(chunked: chunked) { chunk in
      lineBuffer.append(chunk)
      while let newline = lineBuffer.firstIndex(of: 0x0A) {
        let slice = lineBuffer[..<newline]
        guard slice.count <= TamokCLI.Client.maxEventLineBytes else { throw UnixSocketClient.Failure.malformedReply }
        let line = String(data: slice, encoding: .utf8)?.trimmingCharacters(in: CharacterSet(charactersIn: "\r")) ?? ""
        lineBuffer.removeSubrange(...newline)
        guard !line.isEmpty else { continue }
        onLine(line)
        count += 1
        if let limit, count >= limit {
          return false
        }
      }
      guard lineBuffer.count <= TamokCLI.Client.maxEventLineBytes else { throw UnixSocketClient.Failure.malformedReply }
      return !stop()
    }
    if !lineBuffer.isEmpty, limit.map({ count < $0 }) ?? true, !stop(),
       let line = String(data: lineBuffer, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
       !line.isEmpty
    {
      onLine(line)
    }
  }

  private mutating func streamBytes(chunked: Bool, onData: (Data) throws -> Bool) throws {
    if chunked {
      try streamChunkedBytes(onData: onData)
    } else {
      try streamRawBytes(onData: onData)
    }
  }

  private mutating func streamRawBytes(onData: (Data) throws -> Bool) throws {
    while !shouldStop() {
      if !rawBuffer.isEmpty {
        let chunk = rawBuffer
        rawBuffer.removeAll(keepingCapacity: true)
        if try !onData(chunk) {
          return
        }
      }
      guard try fill() else { return }
    }
  }

  private mutating func streamChunkedBytes(onData: (Data) throws -> Bool) throws {
    let crlf = Data("\r\n".utf8)
    while !shouldStop() {
      guard let chunkSize = try readChunkSize(crlf: crlf), chunkSize > 0 else { return }
      if try !consumeChunk(size: chunkSize, crlf: crlf, onData: onData) {
        return
      }
    }
  }

  private mutating func readChunkSize(crlf: Data) throws -> Int? {
    while rawBuffer.range(of: crlf) == nil {
      guard rawBuffer.count <= 64 else { throw UnixSocketClient.Failure.malformedReply }
      guard try fill() else { return nil }
    }
    guard let split = rawBuffer.range(of: crlf),
          let sizeLine = String(data: rawBuffer[..<split.lowerBound], encoding: .utf8)
    else { throw UnixSocketClient.Failure.malformedReply }
    let hex = sizeLine.split(separator: ";", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces) ?? ""
    guard let chunkSize = Int(hex, radix: 16), chunkSize >= 0, chunkSize <= HookLimits.maxBodyBytes else {
      throw UnixSocketClient.Failure.malformedReply
    }
    rawBuffer.removeSubrange(..<split.upperBound)
    return chunkSize
  }

  private mutating func consumeChunk(size: Int, crlf: Data, onData: (Data) throws -> Bool) throws -> Bool {
    var remaining = size
    while remaining > 0, !shouldStop() {
      if rawBuffer.isEmpty {
        guard try fill() else { throw UnixSocketClient.Failure.malformedReply }
      }
      let take = min(remaining, rawBuffer.count)
      let piece = Data(rawBuffer.prefix(take))
      rawBuffer.removeFirst(take)
      remaining -= take
      if try !onData(piece) {
        return false
      }
    }
    while rawBuffer.count < 2, !shouldStop() {
      guard try fill() else { return true }
    }
    if rawBuffer.prefix(2) == crlf {
      rawBuffer.removeFirst(2)
    }
    return true
  }

  private mutating func fill() throws -> Bool {
    guard !eof else { return false }
    var storage = [UInt8](repeating: 0, count: 4096)
    while !shouldStop() {
      var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
      let ready = poll(&descriptor, 1, 100)
      if ready == 0 || (ready < 0 && errno == EINTR) {
        continue
      }
      guard ready > 0 else { throw UnixSocketClient.Failure.unavailable }
      let n = PlatformC.read(fd, &storage, storage.count)
      if n == 0 {
        eof = true
        return false
      }
      if n < 0 {
        if errno == EINTR {
          continue
        }
        throw UnixSocketClient.Failure.unavailable
      }
      rawBuffer.append(contentsOf: storage[..<n])
      return true
    }
    return false
  }
}
