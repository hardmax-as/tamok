#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol

protocol ZmxInputPeer: InteractiveTerminal {
  /// Check a complete plain screen and send on the same authenticated connection.
  func inputIfClear(_ bytes: Data, validate: () throws -> Void) throws
  /// Check a complete plain screen, run an adapter-specific live-screen assertion, and send on the same connection.
  func inputIfVerified(_ bytes: Data, verifyScreen: (String) throws -> Void, validate: () throws -> Void) throws
}

extension ZmxInputPeer {
  func inputIfVerified(_ bytes: Data, verifyScreen _: (String) throws -> Void, validate: () throws -> Void) throws {
    try inputIfClear(bytes, validate: validate)
  }
}

extension ZmxSource: InteractiveSource {
  func attach(_ session: String, instance: UUID) async throws -> any InteractiveTerminal {
    let record = try await writableRecord(for: session)
    guard record.instance == instance else { throw SourceError.stalePrompt }
    return try await verifiedTerminal(for: record)
  }

  /// Kept at 512 bytes (half of macOS's 1,024-byte kernel PTY input queue) so long pastes never overflow the PTY.
  static let pasteChunkLimit = 512
  private static let pasteChunkPause: Duration = .milliseconds(15)

  /// Pin the selected peer once for both the bracketed paste and its delayed Enter.
  public func send(text: String, sessionID: String) async throws {
    let record = try await writableRecord(for: sessionID)
    let peer = try await verifiedTerminal(for: record)
    let chunks = ZmxParsers.textChunks(text)
    var pasteBytes = 0
    for (index, chunk) in chunks.enumerated() {
      let data = Data(chunk.utf8)
      if index == 0 {
        pasteBytes = data.count
      } else if configuration.enterDelay > .zero {
        let settle = max(configuration.enterDelay, KeeperSource.pasteSettleDelay(byteCount: pasteBytes))
        try await Task.sleep(for: settle)
      }
      let chunkSize = configuration.enterDelay > .zero ? Self.pasteChunkLimit : TerminalTurn.inputLimit
      let pause: Duration = configuration.enterDelay > .zero ? Self.pasteChunkPause : .zero
      try await writeUnprompted(
        data, to: peer, record: record, afterInput: index > 0, chunkLimit: chunkSize, interChunkPause: pause
      )
    }
  }

  public func paste(text: String, sessionID: String) async throws {
    let record = try await writableRecord(for: sessionID)
    guard let paste = ZmxParsers.textChunks(text).first else { return }
    let peer = try await verifiedTerminal(for: record)
    let chunkSize = configuration.enterDelay > .zero ? Self.pasteChunkLimit : TerminalTurn.inputLimit
    let pause: Duration = configuration.enterDelay > .zero ? Self.pasteChunkPause : .zero
    try await writeUnprompted(
      Data(paste.utf8), to: peer, record: record, chunkLimit: chunkSize, interChunkPause: pause
    )
  }

  public func send(key: TerminalKey, sessionID: String) async throws {
    let record = try await writableRecord(for: sessionID)
    let peer = try await verifiedTerminal(for: record)
    try await writeUnprompted(Data(ZmxParsers.bytes(for: key).utf8), to: peer, record: record)
  }

  public func inputScreen(sessionID: String) async throws -> String? {
    try await plainScreen(record(for: sessionID).entry)
  }

  func writeUnprompted(
    _ bytes: Data,
    to peer: any ZmxInputPeer,
    record: Record,
    afterInput: Bool = false,
    chunkLimit: Int = TerminalTurn.inputLimit,
    interChunkPause: Duration = .zero
  ) async throws {
    let step = max(1, min(chunkLimit, TerminalTurn.inputLimit))
    for offset in stride(from: 0, to: bytes.count, by: step) {
      if offset > 0, interChunkPause > .zero {
        try await Task.sleep(for: interChunkPause)
      }
      let chunk = bytes.subdata(in: offset ..< min(offset + step, bytes.count))
      do {
        try await writeUnpromptedChunk(chunk, offset: offset, afterInput: afterInput, to: peer, record: record)
      } catch let error as WireError {
        if afterInput || offset > 0 {
          throw TerminalInputCheck.partial
        }
        throw error
      }
    }
  }

  private func writeUnpromptedChunk(
    _ chunk: Data,
    offset: Int,
    afterInput: Bool,
    to peer: any ZmxInputPeer,
    record: Record
  ) async throws {
    try await TerminalInputCheck.current?.check(adapterReadsScreen: true)
    if record.match.agent == .codex, record.enrichment?.codexTUIPort == nil {
      try await validateCodex(record)
    }
    try await TerminalInputCheck.requireClear(plainScreen(record.entry))
    if let port = record.enrichment?.codexTUIPort {
      try await validateCodex(record)
      try await TerminalInputCheck.current?.recheckRecipientAfterScreen()
      // The two processes cannot supply an atomic snapshot. Discard a delayed final capture.
      let expires = ContinuousClock.now + .milliseconds(250)
      try peer.inputIfClear(chunk) {
        guard let pid = record.codexProcess?.pid, codex.ownsTUIListener(pid, port: port),
              records[record.entry.socketKey]?.sessionID == record.sessionID,
              ContinuousClock.now < expires
        else {
          throw SourceError.stalePrompt
        }
      }
      return
    }
    if record.match.agent == .gemini {
      if offset > 0 || (afterInput && configuration.enterDelay > .zero) {
        try await validateGemini(record)
      }
      try await TerminalInputCheck.current?.recheckRecipientAfterScreen()
      let expires = ContinuousClock.now + .milliseconds(250)
      try peer.inputIfClear(chunk) {
        guard let pid = record.match.agentPid,
              let expectedFacts = record.geminiKernelFacts,
              configuration.processFacts(pid) == expectedFacts,
              records[record.entry.socketKey]?.sessionID == record.sessionID,
              ContinuousClock.now < expires
        else {
          throw SourceError.stalePrompt
        }
      }
      return
    }
    try await TerminalInputCheck.current?.recheckRecipientAfterScreen()
    guard records[record.entry.socketKey]?.sessionID == record.sessionID else { throw SourceError.stalePrompt }
    try TerminalInputCheck.write(chunk, to: peer)
  }

  func verifiedTerminal(for record: Record) async throws -> any ZmxInputPeer {
    guard record.writable, let created = record.entry.created,
          ZmxParsers.isAddressable(record.entry.name),
          let timestamp = UInt64(exactly: created.timeIntervalSince1970) else { throw SourceError.stalePrompt }
    let installation = try await interactiveInstallation(record.entry.installation)
    let path = installation.directory.appending(component: record.entry.name).path
    let peer = try await configuration.openTerminal(
      path, record.entry.pid, timestamp, record.match.shellPid, installation.abi
    )
    guard configuration.instanceID(record.entry) == record.instance else { throw SourceError.stalePrompt }
    return peer
  }
}

/// Both verified ABIs use eight-byte headers. A VT screen capture includes cursor
/// and input modes. Send never attaches, elects a leader, starts a shell or resizes the PTY.
final class ZmxInteractive: ZmxInputPeer {
  private let path: String
  private let token: Data
  private let shell: pid_t
  private let abi: ZmxInstallation.ABI

  private init(path: String, token: Data, shell: pid_t, abi: ZmxInstallation.ABI) {
    self.abi = abi
    self.path = path
    self.token = token
    self.shell = shell
  }

  static func open(
    path: String, pid: pid_t, created: UInt64, shell: pid_t, abi: ZmxInstallation.ABI
  ) async throws -> ZmxInteractive {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(with: Result {
          let channel = try ZmxChannel(path: path, abi: abi)
          try channel.send(tag: 6, data: Data())
          let info = try channel.response(tag: 6, limit: 552)
          guard info.count == 552, abi == .packed081 || info[545] == 1,
                info.withUnsafeBytes({ $0.loadUnaligned(fromByteOffset: 8, as: Int32.self) }) == pid,
                info.withUnsafeBytes({ $0.loadUnaligned(fromByteOffset: 528, as: UInt64.self) }) == created,
                Self.isSessionPeer(fd: channel.peer.fileDescriptor, child: pid),
                let token = UnixSocket.peerToken(channel.peer) else { throw SourceError.stalePrompt }
          return ZmxInteractive(path: path, token: token, shell: shell, abi: abi)
        })
      }
    }
  }

  private func channel() throws -> ZmxChannel {
    let channel = try ZmxChannel(path: path, abi: abi)
    guard UnixSocket.peerToken(channel.peer) == token else { throw SourceError.stalePrompt }
    return channel
  }

  private static func isSessionPeer(fd: Int32, child: pid_t) -> Bool {
    guard let creds = PlatformSocket.peerCredentials(fd), creds.pid > 0 else { return false }
    return KernelProcess.facts(child)?.parent == creds.pid && creds.uid == getuid()
  }

  func input(_ bytes: Data) throws {
    guard !bytes.isEmpty, bytes.count <= WireLimits.maxFrameBytes else { throw SourceError.notSupported }
    let channel = try channel()
    for offset in stride(from: 0, to: bytes.count, by: TerminalTurn.inputLimit) {
      let end = min(offset + TerminalTurn.inputLimit, bytes.count)
      try channel.send(tag: 18, data: bytes.subdata(in: offset ..< end))
    }
  }

  func inputIfClear(_ bytes: Data, validate: () throws -> Void) throws {
    try inputIfVerified(bytes, verifyScreen: { _ in }, validate: validate)
  }

  func inputIfVerified(
    _ bytes: Data,
    verifyScreen: (String) throws -> Void,
    validate: () throws -> Void
  ) throws {
    guard !bytes.isEmpty, bytes.count <= TerminalTurn.inputLimit else { throw SourceError.notSupported }
    let channel = try channel()
    // Format 0 with zero scrollback is the plain visible screen. A failed or partial capture refuses input.
    try channel.send(tag: 22, data: Data(repeating: 0, count: 8))
    let screen = try? channel.response(tag: 22, limit: WireLimits.maxScreenBytes)
    let text = screen.flatMap { String(data: $0, encoding: .utf8) }
    try TerminalInputCheck.requireClear(text)
    if let text {
      try verifyScreen(text)
    }
    try TerminalInputCheck.write(bytes) { data in
      try validate()
      try channel.send(tag: 18, data: data)
    }
  }

  func screen() async throws -> TerminalGrid {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async { [self] in
        continuation.resume(with: Result {
          var sizeReader = ZmxScreenSizeReader()
          guard let size = sizeReader.read(device: ZmxScreenSizeReader.device(shellPID: shell)) else {
            throw SourceError.stalePrompt
          }
          let channel = try channel()
          try channel.send(tag: 22, data: Data([1, 0, 0, 0, 0, 0, 0, 0]))
          let vt = try channel.response(tag: 22, limit: TerminalGrid.byteLimit)
          return TerminalGrid(columns: size.columns, rows: size.rows, vt: vt)
        })
      }
    }
  }
}

/// Some 0.8.1 daemons broadcast Output even to history readers. Keep the socket only for this
/// exchange and consume bounded unsolicited data while awaiting the requested complete snapshot.
private struct ZmxChannel {
  let peer: FileHandle
  let abi: ZmxInstallation.ABI

  init(path: String, abi: ZmxInstallation.ABI) throws {
    self.abi = abi
    let fd = socket(AF_UNIX, PlatformSocket.stream, 0)
    guard fd >= 0 else { throw SourceError.notSupported }
    peer = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    guard PlatformSocket.disableSigpipe(fd),
          fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0
    else {
      throw SourceError.notSupported
    }
    try UnixSocketClient.connect(fd, path: path)
  }

  func send(tag: UInt8, data: Data) throws {
    var frame = abi.header(tag: tag, length: UInt32(data.count))
    frame.append(data)
    let count = frame.withUnsafeBytes { PlatformSocket.sendNoSignal(peer.fileDescriptor, $0.baseAddress, $0.count) }
    guard count == frame.count else { throw SourceError.stalePrompt }
  }

  func response(tag: UInt8, limit: Int) throws -> Data {
    let deadline = ContinuousClock.now + .seconds(1)
    var remaining = WireLimits.maxFrameBytes
    while remaining >= 8 {
      let header = try readExactly(8, until: deadline)
      let length = try abi.payloadLength(header)
      if header.first == tag, length <= limit {
        return try readExactly(length, until: deadline)
      }
      guard header.first == 1, length <= remaining - 8 else { throw SourceError.notSupported }
      _ = try readExactly(length, until: deadline)
      remaining -= 8 + length
    }
    throw SourceError.notSupported
  }

  private func readExactly(_ count: Int, until deadline: ContinuousClock.Instant) throws -> Data {
    var bytes = Data(count: count)
    try bytes.withUnsafeMutableBytes { buffer in
      var offset = 0
      while offset < count {
        let remaining = ContinuousClock.now.duration(to: deadline).components
        let ms = remaining.seconds * 1000 + remaining.attoseconds / 1_000_000_000_000_000
        var pollFD = pollfd(fd: peer.fileDescriptor, events: Int16(POLLIN), revents: 0)
        guard ms > 0, poll(&pollFD, 1, Int32(ms)) > 0 else { throw SourceError.stalePrompt }
        let n = PlatformC.read(peer.fileDescriptor, buffer.baseAddress?.advanced(by: offset), count - offset)
        guard n > 0 else { throw SourceError.stalePrompt }
        offset += n
      }
    }
    return bytes
  }
}

extension ZmxInstallation.ABI {
  func header(tag: UInt8, length: UInt32) -> Data {
    let word = switch self {
    case .packed081: UInt64(tag) | UInt64(length) << 8
    case .version1: UInt64(tag) | 0x100 | UInt64(length) << 32
    }
    return withUnsafeBytes(of: word.littleEndian) { Data($0) }
  }

  func payloadLength(_ header: Data) throws -> Int {
    guard header.count == 8 else { throw SourceError.notSupported }
    let offset: Int
    switch self {
    case .packed081: offset = 1
    case .version1:
      guard header[header.startIndex + 1] == 1 else { throw SourceError.notSupported }
      offset = 4
    }
    let word = header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
    return Int(UInt32(littleEndian: word))
  }
}
