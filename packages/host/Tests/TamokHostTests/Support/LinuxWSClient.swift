#if os(Linux)
  import Foundation
  #if canImport(FoundationNetworking)
    import FoundationNetworking
  #endif
  #if canImport(Glibc)
    import Glibc
  #elseif canImport(Musl)
    import Musl
  #endif
  import Synchronization
  @testable import TamokHost
  import TamokProtocol

  /// Minimal RFC 6455 WebSocket test client for Linux, where `FoundationNetworking`'s libcurl lacks WebSockets.
  final class LinuxWSConnection: Sendable {
    enum Failure: Error { case connectFailed, upgradeFailed, closed, timeout, protocolError }

    fileprivate struct Frame {
      let fin: Bool
      let opcode: UInt8
      let payload: Data
    }

    private struct State {
      var fd: Int32 = -1
      var connected = false
      var closed = false
      var closeCode: UInt16 = 0
      var upgradeStatus: Int?
      var buffer = Data()
    }

    private let url: URL?
    private let headers: [String: String]
    private let state = Mutex<State>(State())
    private let connectLock = Mutex(())
    private let sendLock = Mutex(())
    private let receiveLock = Mutex(())

    init(request: URLRequest) {
      url = request.url
      headers = request.allHTTPHeaderFields ?? [:]
      DispatchQueue.global(qos: .userInitiated).async { [weak self] in
        try? self?.ensureConnected()
      }
    }

    deinit { close() }

    var closeCode: UInt16 {
      state.withLock { $0.closeCode }
    }

    var upgradeStatusCode: Int? {
      state.withLock { $0.upgradeStatus }
    }

    func sendText(_ text: String) async throws {
      try await runBlocking {
        try self.ensureConnected()
        try self.sendLock.withLock { _ in
          try self.writeFrame(opcode: 0x1, payload: Data(text.utf8))
        }
      }
    }

    func sendBinary(_ data: Data) async throws {
      try await runBlocking {
        try self.ensureConnected()
        try self.sendLock.withLock { _ in
          try self.writeFrame(opcode: 0x2, payload: data)
        }
      }
    }

    func receiveText(timeout: Duration) async throws -> String {
      try await runBlocking {
        try self.ensureConnected()
        return try self.receiveLock.withLock { _ in
          let data = try self.readMessage(expectedOpcode: 0x1, timeout: timeout)
          return String(bytes: data, encoding: .utf8) ?? ""
        }
      }
    }

    func receiveBinary(timeout: Duration) async throws -> Data {
      try await runBlocking {
        try self.ensureConnected()
        return try self.receiveLock.withLock { _ in
          try self.readMessage(expectedOpcode: 0x2, timeout: timeout)
        }
      }
    }

    func close() {
      let fd = state.withLock { state -> Int32 in
        state.closed = true
        let current = state.fd
        state.fd = -1
        return current
      }
      if fd >= 0 {
        _ = shutdown(fd, Int32(SHUT_RDWR))
        _ = PlatformC.close(fd)
      }
    }

    private func runBlocking<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
      try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
          continuation.resume(with: Result { try work() })
        }
      }
    }
  }

  private extension LinuxWSConnection {
    func ensureConnected() throws {
      try connectLock.withLock { _ in
        if state.withLock({ $0.connected }) {
          return
        }
        if state.withLock({ $0.closed }) {
          throw Failure.closed
        }
        guard let url, let host = url.host else { throw Failure.connectFailed }
        let port = url.port ?? 80
        let fd = try openTCP(host: host, port: port)
        do {
          try writeAll(fd: fd, data: handshakeBytes(url: url, host: host, port: port))
          let leftover = try readUpgradeResponse(fd: fd)
          let accepted = state.withLock { state -> Bool in
            if state.closed {
              return false
            }
            state.fd = fd
            state.connected = true
            state.buffer = leftover
            return true
          }
          if !accepted {
            _ = PlatformC.close(fd)
            throw Failure.closed
          }
        } catch {
          _ = PlatformC.close(fd)
          throw error
        }
      }
    }

    func openTCP(host: String, port: Int) throws -> Int32 {
      let fd = socket(AF_INET, PlatformSocket.stream, 0)
      guard fd >= 0 else { throw Failure.connectFailed }
      var address = sockaddr_in()
      address.sin_family = sa_family_t(AF_INET)
      address.sin_port = in_port_t(UInt16(port).bigEndian)
      address.sin_addr = in_addr(s_addr: inet_addr(host == "localhost" ? "127.0.0.1" : host))
      let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
        }
      }
      guard connected else {
        _ = PlatformC.close(fd)
        throw Failure.connectFailed
      }
      return fd
    }

    func handshakeBytes(url: URL, host: String, port: Int) -> Data {
      let path = (url.path.isEmpty ? "/" : url.path) + (url.query.map { "?\($0)" } ?? "")
      var keyBytes = [UInt8](repeating: 0, count: 16)
      for i in keyBytes.indices {
        keyBytes[i] = UInt8.random(in: 0 ... 255)
      }
      let key = Data(keyBytes).base64EncodedString()
      var lines = [
        "GET \(path) HTTP/1.1",
        "Host: \(host):\(port)",
        "Upgrade: websocket",
        "Connection: Upgrade",
        "Sec-WebSocket-Key: \(key)",
        "Sec-WebSocket-Version: 13",
      ]
      for (name, value) in headers {
        lines.append("\(name): \(value)")
      }
      return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }

    func readUpgradeResponse(fd: Int32) throws -> Data {
      var data = Data()
      let separator = Data("\r\n\r\n".utf8)
      var chunk = [UInt8](repeating: 0, count: 4096)
      let deadline = ContinuousClock.now + .seconds(5)
      while data.range(of: separator) == nil {
        try waitReadable(fd: fd, until: deadline)
        let n = PlatformC.read(fd, &chunk, chunk.count)
        guard n > 0 else { throw Failure.upgradeFailed }
        data.append(contentsOf: chunk[0 ..< n])
        guard data.count <= 65536 else { throw Failure.upgradeFailed }
      }
      guard let range = data.range(of: separator),
            let head = String(data: data[..<range.lowerBound], encoding: .utf8)
      else { throw Failure.upgradeFailed }
      if let firstLine = head.split(separator: "\r\n").first,
         let status = firstLine.split(separator: " ").dropFirst().first.flatMap({ Int($0) })
      {
        state.withLock { $0.upgradeStatus = status }
      }
      guard head.hasPrefix("HTTP/1.1 101") else { throw Failure.upgradeFailed }
      return Data(data[range.upperBound...])
    }

    func readMessage(expectedOpcode: UInt8, timeout: Duration) throws -> Data {
      let deadline = ContinuousClock.now + timeout
      var assembled = Data()
      var inFragment = false
      while true {
        let frame = try readFrame(until: deadline)
        switch frame.opcode {
        case expectedOpcode:
          assembled = frame.payload
          inFragment = !frame.fin
          if frame.fin {
            return assembled
          }
        case 0x0 where inFragment:
          assembled.append(frame.payload)
          if frame.fin {
            return assembled
          }
        case 0x8:
          let code: UInt16 = frame.payload.count >= 2
            ? UInt16(frame.payload[frame.payload.startIndex]) << 8
            | UInt16(frame.payload[frame.payload.startIndex + 1])
            : 1000
          state.withLock { $0.closeCode = code }
          close()
          throw Failure.closed
        case 0x9:
          try? sendLock.withLock { _ in try writeFrame(opcode: 0xA, payload: frame.payload) }
        case 0xA:
          continue
        default:
          throw Failure.protocolError
        }
      }
    }

    func readFrame(until deadline: ContinuousClock.Instant) throws -> Frame {
      let header = try readExact(2, until: deadline)
      let fin = (header[0] & 0x80) != 0
      let opcode = header[0] & 0x0F
      let masked = (header[1] & 0x80) != 0
      var length = Int(header[1] & 0x7F)
      if length == 126 {
        let ext = try readExact(2, until: deadline)
        length = Int(ext[0]) << 8 | Int(ext[1])
      } else if length == 127 {
        let ext = try readExact(8, until: deadline)
        var value: UInt64 = 0
        for byte in ext {
          value = (value << 8) | UInt64(byte)
        }
        guard value <= UInt64(WireLimits.maxFrameBytes * 2) else { throw Failure.protocolError }
        length = Int(value)
      }
      let mask = masked ? try readExact(4, until: deadline) : Data()
      var payload = try readExact(length, until: deadline)
      if masked {
        for i in 0 ..< payload.count {
          payload[i] ^= mask[i % 4]
        }
      }
      return Frame(fin: fin, opcode: opcode, payload: payload)
    }

    func readExact(_ count: Int, until deadline: ContinuousClock.Instant) throws -> Data {
      if count == 0 {
        return Data()
      }
      var chunk = [UInt8](repeating: 0, count: 8192)
      while true {
        if let taken = state.withLock({ state -> Data? in
          guard state.buffer.count >= count else { return nil }
          let out = Data(state.buffer.prefix(count))
          state.buffer.removeFirst(count)
          return out
        }) {
          return taken
        }
        let fd = state.withLock { $0.fd }
        guard fd >= 0 else { throw Failure.closed }
        try waitReadable(fd: fd, until: deadline)
        let n = PlatformC.read(fd, &chunk, chunk.count)
        if n == 0 {
          throw Failure.closed
        }
        if n < 0 {
          if errno == EINTR {
            continue
          }
          throw Failure.closed
        }
        state.withLock { $0.buffer.append(contentsOf: chunk[0 ..< n]) }
      }
    }

    func waitReadable(fd: Int32, until deadline: ContinuousClock.Instant) throws {
      let remaining = ContinuousClock.now.duration(to: deadline).components
      let ms = remaining.seconds * 1000 + remaining.attoseconds / 1_000_000_000_000_000
      guard ms > 0 else { throw Failure.timeout }
      var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
      let rc = poll(&pfd, 1, Int32(min(ms, 5000)))
      if rc == 0 {
        throw Failure.timeout
      }
      if rc < 0, errno != EINTR {
        throw Failure.closed
      }
    }

    func writeFrame(opcode: UInt8, payload: Data) throws {
      let fd = state.withLock { $0.fd }
      guard fd >= 0 else { throw Failure.closed }
      var frame = Data()
      frame.append(0x80 | opcode)
      let len = payload.count
      if len < 126 {
        frame.append(0x80 | UInt8(len))
      } else if len <= 0xFFFF {
        frame.append(0x80 | 126)
        frame.append(UInt8((len >> 8) & 0xFF))
        frame.append(UInt8(len & 0xFF))
      } else {
        frame.append(0x80 | 127)
        for shift in stride(from: 56, through: 0, by: -8) {
          frame.append(UInt8((UInt64(len) >> shift) & 0xFF))
        }
      }
      let mask: [UInt8] = [
        UInt8.random(in: 0 ... 255), UInt8.random(in: 0 ... 255),
        UInt8.random(in: 0 ... 255), UInt8.random(in: 0 ... 255),
      ]
      frame.append(contentsOf: mask)
      for (index, byte) in payload.enumerated() {
        frame.append(byte ^ mask[index % 4])
      }
      try writeAll(fd: fd, data: frame)
    }

    func writeAll(fd: Int32, data: Data) throws {
      var offset = 0
      while offset < data.count {
        let written = data.withUnsafeBytes { raw in
          send(fd, raw.baseAddress?.advanced(by: offset), data.count - offset, PlatformSocket.sendNoSignalFlags)
        }
        if written > 0 {
          offset += written
          continue
        }
        if written < 0, errno == EINTR {
          continue
        }
        throw Failure.closed
      }
    }
  }
#endif
