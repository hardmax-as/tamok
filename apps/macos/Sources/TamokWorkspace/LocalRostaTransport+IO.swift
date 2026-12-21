import Darwin
import Foundation
import SwiftTerm

nonisolated extension LocalRostaTransport {
  private enum WriteAction {
    case ignore
    case fail(refused: Bool)
    case resumeWriter(DispatchSourceWrite)
  }

  private enum FlushAction {
    case keep
    case fail(refused: Bool)
    case suspendWriter(DispatchSourceWrite)
  }

  func sendInputFramesOnQueue(_ bytes: [UInt8]) {
    guard SocketIdentity(socketPath) == expectedIdentity else {
      finishOnQueue(refused: false, busy: false)
      return
    }
    var frames: [UInt8] = []
    frames.reserveCapacity(bytes.count * 4)
    for byte in bytes {
      frames.append(1)
      frames.append(0x49)
      frames.append(byte)
      frames.append(0)
    }
    enqueueWriteOnQueue(frames)
  }

  func enqueueWriteOnQueue(_ bytes: [UInt8]) {
    guard !bytes.isEmpty else { return }
    let action: WriteAction = io.withLock { state in
      Self.queueWriteLocked(&state, bytes: bytes)
    }
    switch action {
    case .ignore: break
    case let .fail(refused): finishOnQueue(refused: refused, busy: false)
    case let .resumeWriter(writer): writer.resume()
    }
  }

  private static func queueWriteLocked(_ state: inout IOState, bytes: [UInt8]) -> WriteAction {
    guard state.phase != .closed, state.fd >= 0 else { return .ignore }
    let pending = state.pendingWrites.count - state.writeOffset
    guard pending + bytes.count <= Self.maxPendingWriteBytes else {
      state.inputOverflowed = true
      return .fail(refused: false)
    }
    if pending == 0 {
      let written = Self.writeNonblocking(fd: state.fd, bytes: bytes, offset: 0)
      if written < 0 {
        return .fail(refused: state.phase == .handshaking)
      }
      if written == bytes.count {
        return .ignore
      }
      state.pendingWrites = Array(bytes[written...])
      state.writeOffset = 0
    } else {
      if state.writeOffset > 0 {
        state.pendingWrites.removeFirst(state.writeOffset)
        state.writeOffset = 0
      }
      state.pendingWrites.append(contentsOf: bytes)
    }
    guard !state.writeSourceResumed, let writer = state.writeSource else { return .ignore }
    state.writeSourceResumed = true
    return .resumeWriter(writer)
  }

  func flushWritesOnQueue() {
    let action: FlushAction = io.withLock { state in
      guard state.phase != .closed, state.fd >= 0 else { return .keep }
      while state.writeOffset < state.pendingWrites.count {
        let written = Self.writeNonblocking(fd: state.fd, bytes: state.pendingWrites, offset: state.writeOffset)
        if written < 0 {
          return .fail(refused: state.phase == .handshaking)
        }
        if written == 0 {
          return .keep
        }
        state.writeOffset += written
      }
      state.pendingWrites.removeAll(keepingCapacity: false)
      state.writeOffset = 0
      guard state.writeSourceResumed, let writer = state.writeSource else { return .keep }
      state.writeSourceResumed = false
      return .suspendWriter(writer)
    }
    switch action {
    case .keep: break
    case let .fail(refused): finishOnQueue(refused: refused, busy: false)
    case let .suspendWriter(writer): writer.suspend()
    }
  }

  func finishOnQueue(refused: Bool, busy: Bool) {
    if refused, !busy, let retrySize = prepareLegacyFallbackOnQueue() {
      connectOnQueue(cols: retrySize.0, rows: retrySize.1)
      return
    }
    if !refused, !busy {
      // A write can fail before the read side sees the keeper's last bytes, such as the release trailer.
      drainOnQueue()
    }
    let (released, overflowed) = io.withLock { state in (state.tail == Self.releasedTrailer, state.inputOverflowed) }
    guard closeOnQueue() else { return }
    let onRefused = onRefused
    let onDisconnect = onDisconnect
    let reason: Disconnect = busy ? .busy : released ? .released : overflowed ? .inputOverflow : .dropped
    DispatchQueue.main.async {
      if refused {
        onRefused()
      } else {
        onDisconnect(reason)
      }
    }
  }

  /// Reads what the attached socket still holds, at most 64 KiB, without waiting.
  private func drainOnQueue() {
    let descriptor = io.withLock { state in state.phase == .attached ? state.fd : Int32(-1) }
    guard descriptor >= 0 else { return }
    var buffer = [UInt8](repeating: 0, count: 16384)
    for _ in 0 ..< 4 {
      let count = Darwin.read(descriptor, &buffer, buffer.count)
      guard count > 0 else { return }
      consumeReadBytesOnQueue(Array(buffer[0 ..< count]))
    }
  }

  /// If a running pre-0.2.5 keeper rejected the wide `'N'` attach, cleanly tear down the rejected socket
  /// and retry once with the legacy 4-byte `'L'` attach (`160×64`).
  private func prepareLegacyFallbackOnQueue() -> (UInt16, UInt16)? {
    struct Fallback {
      let writer: DispatchSourceWrite?
      let writerWasResumed: Bool
      let reader: DispatchSourceRead?
      let fd: Int32
      let cols: UInt16
      let rows: UInt16
    }
    let fallback: Fallback? = io.withLock { state in
      guard state.phase == .handshaking, state.active, state.usingWideProtocol, !state.fallbackAttempted else {
        return nil
      }
      state.usingWideProtocol = false
      state.fallbackAttempted = true
      state.receipt.removeAll(keepingCapacity: false)
      state.pendingWrites.removeAll(keepingCapacity: false)
      state.writeOffset = 0
      let target = state.queuedSize ?? (state.lastCols, state.lastRows)
      let result = Fallback(
        writer: state.writeSource, writerWasResumed: state.writeSourceResumed,
        reader: state.readSource, fd: state.fd, cols: max(target.0, 1), rows: max(target.1, 1)
      )
      state.writeSource = nil
      state.writeSourceResumed = false
      state.readSource = nil
      state.fd = -1
      return result
    }
    guard let fallback else { return nil }
    if let writer = fallback.writer {
      if !fallback.writerWasResumed {
        writer.resume()
      }
      writer.cancel()
    } else if let reader = fallback.reader {
      reader.cancel()
    } else if fallback.fd >= 0 {
      Darwin.close(fallback.fd)
    }
    return (fallback.cols, fallback.rows)
  }

  @discardableResult
  func closeOnQueue() -> Bool {
    struct Cleanup {
      let writer: DispatchSourceWrite?
      let writerWasResumed: Bool
      let reader: DispatchSourceRead?
      let fd: Int32
    }
    let cleanup: Cleanup? = io.withLock { state in
      guard state.phase != .closed else { return nil }
      state.phase = .closed
      state.active = false
      state.pendingWrites.removeAll(keepingCapacity: false)
      state.writeOffset = 0
      state.queuedInput.removeAll(keepingCapacity: false)
      state.queuedSize = nil
      let result = Cleanup(
        writer: state.writeSource, writerWasResumed: state.writeSourceResumed,
        reader: state.readSource, fd: state.fd
      )
      state.writeSource = nil
      state.writeSourceResumed = false
      state.readSource = nil
      state.fd = -1
      return result
    }
    guard let cleanup else { return false }
    if let writer = cleanup.writer {
      if !cleanup.writerWasResumed {
        writer.resume()
      }
      writer.cancel()
    } else if let reader = cleanup.reader {
      reader.cancel()
    } else if cleanup.fd >= 0 {
      Darwin.close(cleanup.fd)
    }
    return true
  }

  static func writeNonblocking(fd: Int32, bytes: [UInt8], offset: Int) -> Int {
    bytes.withUnsafeBytes { raw in
      guard let base = raw.baseAddress else { return 0 }
      var total = 0
      let remaining = bytes.count - offset
      while total < remaining {
        let count = Darwin.write(fd, base + offset + total, remaining - total)
        if count > 0 {
          total += count
        } else if count < 0, errno == EINTR {
          continue
        } else if count < 0, errno == EAGAIN {
          return total
        } else {
          return -1
        }
      }
      return total
    }
  }

  static func openUnixSocket(path: String) -> Int32? {
    var address = sockaddr_un()
    let utf8 = path.utf8
    guard !utf8.isEmpty, utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: utf8) }
    let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { return nil }
    guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0 else {
      Darwin.close(descriptor)
      return nil
    }
    var noSigPipe: Int32 = 1
    _ = setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
    let connected = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard connected == 0, fcntl(descriptor, F_SETFL, O_NONBLOCK) == 0 else {
      Darwin.close(descriptor)
      return nil
    }
    return descriptor
  }
}

extension LocalTerminal {
  func stopTransports() {
    rostaTransport?.close()
    rostaTransport = nil
    process?.terminate()
    process = nil
  }

  func startProcess(executable: String, args: [String], environment: [String], currentDirectory: String) {
    stopTransports()
    let process = LocalProcess(delegate: self, dispatchQueue: .main)
    self.process = process
    // SwiftTerm forks here without closing inherited descriptors: never while a command's pipe is being made.
    ProcessLaunch.forking {
      process.startProcess(
        executable: executable,
        args: args,
        environment: environment,
        currentDirectory: currentDirectory
      )
    }
  }

  func sendTransportBytes(_ bytes: [UInt8]) {
    if let rostaTransport, rostaTransport.isActive {
      rostaTransport.send(bytes)
    } else if let process, process.running {
      process.send(data: bytes[...])
    }
  }

  var hasActiveTransport: Bool {
    rostaTransport?.isActive == true || process?.running == true
  }

  func processFailedToStart(_: LocalProcess, error _: LocalProcessError) {
    didExit?()
  }

  func processTerminated(_: LocalProcess, exitCode _: Int32?) {
    didExit?()
  }

  /// Attaches directly to a local Tamok Rosta keeper over its Unix domain socket without spawning a helper process.
  func startRostaDirect(
    socketPath: String,
    expectedIdentity: SocketIdentity,
    after delay: Duration = .zero,
    onRefused: @escaping @MainActor () -> Void,
    onEnded: @escaping @MainActor (LocalRostaTransport.Disconnect) -> Void
  ) {
    stopTransports()
    let transport = LocalRostaTransport(
      socketPath: socketPath,
      expectedIdentity: expectedIdentity,
      onOutput: { [weak self] bytes in
        self?.dataReceived(slice: bytes[...])
      },
      onRefused: { [weak self] in
        guard let self, !isClosed else { return }
        rostaTransport = nil
        onRefused()
      },
      onDisconnect: { [weak self] reason in
        guard let self, !isClosed else { return }
        rostaTransport = nil
        onEnded(reason)
      }
    )
    rostaTransport = transport
    let size = getWindowSize()
    transport.start(columns: Int(size.ws_col), rows: Int(size.ws_row), after: delay)
  }
}

extension LocalWorkspace {
  func startRostaProcess(
    on view: LocalTerminal, shell: LocalShell, rosta: RostaInstallation, after delay: Duration = .zero
  ) {
    if let identity = shell.socket, environment["TAMOK_ROSTA_FORCE_SUBPROCESS"] != "1" {
      let path = rosta.socketPath(for: shell.name)
      view.startRostaDirect(socketPath: path, expectedIdentity: identity, after: delay) { [weak self, weak view] in
        guard let self, let view, attachments[shell.id] === view else { return }
        view.directAttachRefused = true
        startRostaSubprocess(on: view, shell: shell, rosta: rosta)
      } onEnded: { [weak self, weak view] reason in
        guard let self, let view, attachments[shell.id] === view else { return }
        rostaViewerEnded(shell, on: view, reason: reason)
      }
      return
    }
    startRostaSubprocess(on: view, shell: shell, rosta: rosta)
  }

  func startRostaSubprocess(on view: LocalTerminal, shell: LocalShell, rosta: RostaInstallation) {
    var env = environment
    env["TERM"] = "xterm-256color"
    env["COLORTERM"] = "truecolor"
    env["COLORFGBG"] = TerminalThemePalette.palette(for: terminalBackdrop).colorFGBG
    env["TAMOK_KEEPER_DIRECTORY"] = rosta.sessionsDirectory.path
    applyTerminalEnvironment(&env, for: shell.folder)
    view.startProcess(
      executable: rosta.rostaExecutable,
      args: rosta.attachArguments(for: shell.name),
      environment: env.map { "\($0.key)=\($0.value)" },
      currentDirectory: "/"
    )
  }
}
