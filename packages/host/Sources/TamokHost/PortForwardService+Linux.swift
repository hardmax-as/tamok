#if !canImport(Network)
  import Dispatch
  import Foundation
  #if canImport(Glibc)
    import Glibc
  #elseif canImport(Musl)
    import Musl
  #endif
  import Synchronization
  import TamokProtocol

  public typealias DefaultLoopbackTCPConnector = POSIXLoopbackTCPConnector

  private func posixConnect(_ fd: Int32, _ addr: UnsafePointer<sockaddr>, _ len: socklen_t) -> Int32 {
    connect(fd, addr, len)
  }

  /// Production loopback-only TCP dialer for Linux using POSIX sockets.
  /// Structurally refuses any host other than numeric `"127.0.0.1"` or `"::1"` (zero DNS resolution).
  public struct POSIXLoopbackTCPConnector: LoopbackTCPConnector {
    public init() {}

    public func connect(
      host: String,
      port: Int,
      timeout: Duration
    ) async throws(PortForwardError) -> any LoopbackTCPStream {
      guard host == "127.0.0.1" || host == "::1", (1 ... 65535).contains(port) else {
        throw .invalidTarget
      }
      let result: Result<Int32, PortForwardError> = await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
          continuation.resume(returning: Self.dialBlocking(host: host, port: UInt16(port), timeout: timeout))
        }
      }
      switch result {
      case let .success(fd):
        return POSIXLoopbackTCPStream(fd: fd)
      case let .failure(error):
        throw error
      }
    }

    private static func dialBlocking(host: String, port: UInt16, timeout: Duration) -> Result<Int32, PortForwardError> {
      let family = host == "::1" ? AF_INET6 : AF_INET
      let fd = socket(family, PlatformSocket.stream, 0)
      guard fd >= 0 else {
        return .failure(.connectFailed("Could not create socket for \(host):\(port)."))
      }
      _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
      _ = PlatformSocket.disableSigpipe(fd)
      let flags = fcntl(fd, F_GETFL)
      _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

      let rc = startConnect(fd: fd, host: host, port: port)
      if rc == 0 {
        _ = fcntl(fd, F_SETFL, flags)
        return .success(fd)
      }
      guard errno == EINPROGRESS else {
        let code = errno
        _ = PlatformC.close(fd)
        return .failure(.connectFailed("Could not connect to \(host):\(port) (errno \(code))."))
      }

      let wait = waitWritable(fd: fd, host: host, port: port, timeout: timeout)
      if case let .failure(error) = wait {
        _ = PlatformC.close(fd)
        return .failure(error)
      }
      _ = fcntl(fd, F_SETFL, flags)
      return .success(fd)
    }

    private static func startConnect(fd: Int32, host: String, port: UInt16) -> Int32 {
      if host == "::1" {
        var addr = sockaddr_in6()
        addr.sin6_family = sa_family_t(AF_INET6)
        addr.sin6_port = in_port_t(port.bigEndian)
        addr.sin6_addr = in6addr_loopback
        return withUnsafePointer(to: &addr) {
          $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            posixConnect(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
          }
        }
      }
      var addr = sockaddr_in()
      addr.sin_family = sa_family_t(AF_INET)
      addr.sin_port = in_port_t(port.bigEndian)
      addr.sin_addr = in_addr(s_addr: UInt32(INADDR_LOOPBACK).bigEndian)
      return withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          posixConnect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
      }
    }

    private static func waitWritable(
      fd: Int32, host: String, port: UInt16, timeout: Duration
    ) -> Result<Void, PortForwardError> {
      let deadline = ContinuousClock.now + timeout
      while true {
        let left = deadline - ContinuousClock.now
        guard left > .zero else {
          return .failure(.connectFailed("Timed out connecting to \(host):\(port)."))
        }
        let ms = left.components.seconds * 1000 + left.components.attoseconds / 1_000_000_000_000_000
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let ready = poll(&pfd, 1, Int32(min(max(ms, 1), 1000)))
        if ready == 0 || (ready < 0 && errno == EINTR) {
          continue
        }
        guard ready > 0 else {
          return .failure(.connectFailed("Could not connect to \(host):\(port) (errno \(errno))."))
        }
        var soError: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &len) == 0, soError == 0 else {
          return .failure(.connectFailed("Could not connect to \(host):\(port) (errno \(soError))."))
        }
        return .success(())
      }
    }
  }

  /// `LoopbackTCPStream` backed by a connected POSIX socket on Linux.
  /// Reference-counts in-flight syscalls so `close()` wakes peers with `shutdown` and closes the FD only after
  /// every active I/O operation exits (preventing concurrent FD-reuse races).
  final class POSIXLoopbackTCPStream: LoopbackTCPStream {
    private struct State {
      var fd: Int32
      var activeOps = 0
      var closing = false
    }

    private let state: Mutex<State>

    init(fd: Int32) {
      state = Mutex(State(fd: fd))
    }

    func read(maxLength: Int) async throws -> Data {
      let limit = max(1, min(maxLength, PortForwardLimits.maxFrameBytes))
      return try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
          continuation.resume(with: Result {
            try self.readBlocking(limit: limit)
          })
        }
      }
    }

    func write(_ data: Data) async throws {
      guard !data.isEmpty else { return }
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
        DispatchQueue.global(qos: .userInitiated).async {
          continuation.resume(with: Result {
            try self.writeBlocking(data)
          })
        }
      }
    }

    func closeWrite() async {
      guard let fd = beginOp() else { return }
      defer { endOp() }
      _ = shutdown(fd, Int32(SHUT_WR))
    }

    func close() async {
      closeFD()
    }

    deinit {
      closeFD()
    }

    private func beginOp() -> Int32? {
      state.withLock { current in
        guard !current.closing, current.fd >= 0 else { return nil }
        current.activeOps += 1
        return current.fd
      }
    }

    private func endOp() {
      let fdToClose = state.withLock { current -> Int32 in
        current.activeOps -= 1
        if current.closing, current.activeOps == 0, current.fd >= 0 {
          let fd = current.fd
          current.fd = -1
          return fd
        }
        return -1
      }
      if fdToClose >= 0 {
        _ = PlatformC.close(fdToClose)
      }
    }

    private func closeFD() {
      let fdToShutdown = state.withLock { current -> Int32 in
        guard !current.closing else { return -1 }
        current.closing = true
        guard current.fd >= 0 else { return -1 }
        current.activeOps += 1
        return current.fd
      }
      guard fdToShutdown >= 0 else { return }
      _ = shutdown(fdToShutdown, Int32(SHUT_RDWR))
      endOp()
    }

    private func readBlocking(limit: Int) throws -> Data {
      guard let fd = beginOp() else { return Data() }
      defer { endOp() }
      var buffer = [UInt8](repeating: 0, count: limit)
      while true {
        if state.withLock({ $0.closing }) {
          return Data()
        }
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let ready = poll(&pfd, 1, 100)
        if ready == 0 || (ready < 0 && errno == EINTR) {
          continue
        }
        guard ready > 0 else { return Data() }
        let n = PlatformC.read(fd, &buffer, buffer.count)
        if n == 0 {
          return Data()
        }
        if n < 0 {
          if errno == EINTR {
            continue
          }
          if state.withLock({ $0.closing }) {
            return Data()
          }
          throw PortForwardError.closed
        }
        return Data(buffer[0 ..< n])
      }
    }

    private func writeBlocking(_ data: Data) throws {
      guard let fd = beginOp() else { throw PortForwardError.closed }
      defer { endOp() }
      try data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var offset = 0
        while offset < raw.count {
          if state.withLock({ $0.closing }) {
            throw PortForwardError.closed
          }
          let written = send(fd, base.advanced(by: offset), raw.count - offset, PlatformSocket.sendNoSignalFlags)
          if written > 0 {
            offset += written
            continue
          }
          if written < 0, errno == EINTR {
            continue
          }
          throw PortForwardError.closed
        }
      }
    }
  }
#endif
