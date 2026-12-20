#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Dispatch
import Foundation
import TamokProtocol

/// History capture and read-only live `tail` streaming for `RostaSession`.
extension RostaSession {
  func history(options: RostaHistoryOptions, io: RostaIO) async throws {
    if options.screenOnly || options.scrollbackLines == 0 {
      let screen = try await captureActiveScreenVT()
      try emitHistoryOutput(vt: screen, plain: nil, format: options.format, io: io)
      return
    }
    if let scrollback = options.scrollbackLines {
      if options.format == .vt {
        try await io.writeStdout(captureSnapshotVT())
        return
      }
      let plain = try await readScrollbackPlain(extraLines: scrollback)
      try emitHistoryOutput(vt: nil, plain: plain, format: options.format, io: io)
      return
    }
    if options.format == .vt {
      try await io.writeStdout(captureSnapshotVT())
      return
    }
    try await emitFullHistory(format: options.format, io: io)
  }

  private func emitFullHistory(format: RostaHistoryOptions.Format, io: RostaIO) async throws {
    let pages = try await readAllHistoryPages()
    if pages.isEmpty {
      let screen = try await captureActiveScreenVT()
      try emitHistoryOutput(vt: screen, plain: nil, format: format, io: io)
      return
    }
    if format == .html {
      let combined = pages.reversed().reduce(into: Data()) { $0.append($1) }
      try io.writeStdout(Data(RostaText.wrapHTML(RostaText.stripANSI(combined)).utf8))
    } else {
      for page in pages.reversed() {
        try io.writeStdout(page)
      }
    }
  }

  private func emitHistoryOutput(
    vt: Data?,
    plain: String?,
    format: RostaHistoryOptions.Format,
    io: RostaIO
  ) throws {
    switch format {
    case .vt:
      try io.writeStdout(vt ?? Data((plain ?? "").utf8))
    case .plain:
      try io.writeStdout(Data((plain ?? RostaText.stripANSI(vt ?? Data())).utf8))
    case .html:
      let text = plain ?? RostaText.stripANSI(vt ?? Data())
      try io.writeStdout(Data(RostaText.wrapHTML(text).utf8))
    }
  }

  func captureActiveScreenVT() async throws -> Data {
    guard let handle = directory.connect(endpoint, name: row.id, request: .screen) else {
      throw RostaError("Session changed while reading screen.")
    }
    defer { try? handle.close() }
    let grid = try await KeeperScreen.grid(handle, oneShot: true)
    guard directory.contains(endpoint, name: row.id) else {
      throw RostaError("Session changed while reading screen.")
    }
    return grid.vt
  }

  private func captureSnapshotVT() async throws -> Data {
    guard let handle = connectSnapshot() else {
      throw RostaError("Session changed while capturing VT snapshot.")
    }
    defer { try? handle.close() }
    _ = shutdown(handle.fileDescriptor, Int32(SHUT_WR))
    return try await readUntilEOF(handle, limit: 65536)
  }

  private func connectSnapshot() -> FileHandle? {
    guard directory.contains(endpoint, name: row.id) else { return nil }
    let fd = PlatformC.socket(AF_UNIX, PlatformSocket.stream, 0)
    guard fd >= 0 else { return nil }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
          PlatformSocket.disableSigpipe(fd),
          PlatformSocket.connectUnix(fd, path: endpoint.path) == 0,
          PlatformSocket.peerCredentials(fd)?.uid == geteuid(),
          directory.contains(endpoint, name: row.id)
    else { return nil }
    let frame: [UInt8] = [1, 0x41, 0, 0]
    guard PlatformSocket.sendNoSignal(fd, frame, frame.count) == frame.count else { return nil }
    return handle
  }

  private func readUntilEOF(_ handle: FileHandle, limit: Int) async throws -> Data {
    let deadline = ContinuousClock.now + .seconds(2)
    var out = Data()
    var buf = [UInt8](repeating: 0, count: 4096)
    while ContinuousClock.now < deadline {
      let n = PlatformC.read(handle.fileDescriptor, &buf, buf.count)
      if n > 0 {
        guard out.count + n <= limit else { throw RostaError("Snapshot exceeded size limit.") }
        out.append(buf, count: n)
      } else if n == 0 {
        return out
      } else if errno == EAGAIN {
        await KeeperScreen.waitForReadability(handle, until: deadline)
      } else if errno != EINTR {
        throw RostaError("Failed reading snapshot from session.")
      }
    }
    throw RostaError("Timed out reading snapshot from session.")
  }

  private func readAllHistoryPages() async throws -> [Data] {
    guard endpoint.hasHistory else { throw RostaError("This rosta session does not offer history.v1.") }
    let instance = SHA256.hash(data: peer).map { String(format: "%02x", $0) }.joined()
    var offset: UInt64?
    var pages: [Data] = []
    var total = 0
    repeat {
      guard let handle = directory.connect(endpoint, name: row.id, request: .history(offset: offset ?? 0, peer: peer))
      else { throw RostaError("Session changed while reading history.") }
      defer { try? handle.close() }
      guard let page = try await KeeperHistory.read(handle, instance: instance, before: offset) else {
        guard offset == nil else { throw KeeperHistory.expired }
        break
      }
      let data = Data(page.text.utf8)
      total += data.count
      guard total <= 64 * 1024 * 1024 + 65536, pages.count < 262_146 else { throw RostaError("History too large.") }
      pages.append(data)
      offset = page.older?.offset
    } while offset != nil
    guard directory.contains(endpoint, name: row.id) else {
      throw RostaError("Session changed while reading history.")
    }
    return pages
  }

  private func readScrollbackPlain(extraLines: Int) async throws -> String {
    let screenPlain = try await RostaText.stripANSI(captureActiveScreenVT())
    let screenLineCount = max(1, screenPlain.split(separator: "\n", omittingEmptySubsequences: false).count)
    guard endpoint.hasHistory else { return screenPlain }
    let wantedLines = screenLineCount + extraLines
    let instance = SHA256.hash(data: peer).map { String(format: "%02x", $0) }.joined()
    var offset: UInt64?
    var pages: [String] = []
    var collected = 0
    repeat {
      guard let handle = directory.connect(endpoint, name: row.id, request: .history(offset: offset ?? 0, peer: peer))
      else { throw RostaError("Session changed while reading history.") }
      defer { try? handle.close() }
      guard let page = try await KeeperHistory.read(handle, instance: instance, before: offset) else { break }
      pages.append(page.text)
      collected += page.text.split(separator: "\n", omittingEmptySubsequences: false).count
      offset = page.older?.offset
    } while offset != nil && collected < wantedLines
    guard !pages.isEmpty else {
      return screenPlain
    }
    let joined = pages.reversed().joined()
    let lines = joined.split(separator: "\n", omittingEmptySubsequences: false)
    return lines.count <= wantedLines ? joined : lines.suffix(wantedLines).joined(separator: "\n")
  }

  static func tail(sessions: [RostaSession], io: RostaIO) async throws {
    let multi = sessions.count > 1
    let stopSignal = RostaSignalCancel()
    defer { stopSignal.cancel() }
    let runner = Task {
      await withTaskGroup(of: Void.self) { group in
        for session in sessions {
          group.addTask {
            await session.streamTail(prefix: multi ? "[\(session.row.id)] " : nil, io: io)
          }
        }
        await group.waitForAll()
      }
    }
    stopSignal.onSignal { runner.cancel() }
    await withTaskCancellationHandler {
      await runner.value
    } onCancel: {
      runner.cancel()
    }
  }

  private func streamTail(prefix: String?, io: RostaIO) async {
    guard let handle = directory.connect(
      endpoint, name: row.id, request: .progressiveAttach(columns: 0, rows: 0, peer: peer)
    ) else { return }
    defer { try? handle.close() }
    var lineBuffer = ""
    while !Task.isCancelled {
      guard let frame = await readNextTailFrame(handle) else { break }
      if !frame.isEmpty {
        emitTailChunk(frame, prefix: prefix, lineBuffer: &lineBuffer, io: io)
      }
    }
    if let prefix, !lineBuffer.isEmpty {
      try? io.writeStdout(Data((prefix + lineBuffer + "\n").utf8))
    }
  }

  private func readNextTailFrame(_ handle: FileHandle) async -> Data? {
    guard let header = await readExactAsync(handle, count: 4), header[0] == 1 else { return nil }
    switch header[1] {
    case 0x56, 0x4F:
      guard let lenBytes = await readExactAsync(handle, count: 4) else { return nil }
      let len = lenBytes.reduce(0) { $0 << 8 | Int($1) }
      guard len <= 1_048_576, let payload = await readExactAsync(handle, count: len) else { return nil }
      return header[1] == 0x4F ? Data(payload) : Data()
    case 0x59:
      return await readExactAsync(handle, count: 16) != nil ? Data() : nil
    case 0x42:
      guard let meta = await readExactAsync(handle, count: 16) else { return nil }
      let len = meta[12 ..< 16].reduce(0) { $0 << 8 | Int($1) }
      guard len <= 65536, await readExactAsync(handle, count: len) != nil else { return nil }
      return Data()
    case 0x45:
      return await readExactAsync(handle, count: 8) != nil ? Data() : nil
    default:
      return nil
    }
  }

  private func emitTailChunk(_ payload: Data, prefix: String?, lineBuffer: inout String, io: RostaIO) {
    let text = RostaText.stripANSI(payload)
    guard !text.isEmpty else { return }
    guard let prefix else {
      try? io.writeStdout(Data(text.utf8))
      return
    }
    lineBuffer += text
    while let nl = lineBuffer.firstIndex(of: "\n") {
      let line = String(lineBuffer[..<nl])
      lineBuffer = String(lineBuffer[lineBuffer.index(after: nl)...])
      try? io.writeStdout(Data((prefix + line + "\n").utf8))
    }
  }

  private func readExactAsync(_ handle: FileHandle, count: Int) async -> [UInt8]? {
    guard count > 0 else { return [] }
    var out: [UInt8] = []
    out.reserveCapacity(count)
    var buf = [UInt8](repeating: 0, count: min(count, 4096))
    while out.count < count, !Task.isCancelled {
      let n = PlatformC.read(handle.fileDescriptor, &buf, min(buf.count, count - out.count))
      if n > 0 {
        out.append(contentsOf: buf.prefix(n))
      } else if n < 0, errno == EINTR {
        continue
      } else if n < 0, errno == EAGAIN {
        await KeeperScreen.waitForReadability(handle, until: .now + .milliseconds(250))
      } else {
        return nil
      }
    }
    return out.count == count ? out : nil
  }
}

/// Cancels long-running read-only CLI streams (`rosta tail`) cleanly on `SIGINT` or `SIGTERM`.
private final class RostaSignalCancel {
  private let sources: [DispatchSourceSignal]

  init() {
    let queue = DispatchQueue(label: "tamok.rosta.tail.signal")
    sources = [SIGINT, SIGTERM].map { sig in
      signal(sig, SIG_IGN)
      return DispatchSource.makeSignalSource(signal: sig, queue: queue)
    }
  }

  func onSignal(_ handler: @escaping @Sendable () -> Void) {
    for source in sources {
      source.setEventHandler(handler: handler)
      source.resume()
    }
  }

  func cancel() {
    for source in sources {
      source.cancel()
    }
    signal(SIGINT, SIG_DFL)
    signal(SIGTERM, SIG_DFL)
  }
}
