#if canImport(CFNetwork)
  import CFNetwork
#endif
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

/// The address is stable for one host data directory, even when the directory exceeds sun_path.
enum HookSocket {
  static func address(directory: URL) -> URL {
    let canonical = directory.standardizedFileURL.resolvingSymlinksInPath().path
    let digest = SHA256.hash(data: Data(canonical.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    return URL(fileURLWithPath: "/tmp/tamok-hooks-\(getuid())", isDirectory: true).appending(path: digest)
  }

  /// Hold a lock across bind and shutdown. Hummingbird removes a stale socket when binding.
  static func reserve(_ url: URL) throws -> FileHandle {
    let directory = url.deletingLastPathComponent().path
    guard mkdir(directory, 0o700) == 0 || errno == EEXIST else { throw UnixSocketClient.Failure.unavailable }
    var info = stat()
    guard lstat(directory, &info) == 0, info.st_uid == getuid(),
          info.st_mode & S_IFMT == S_IFDIR, info.st_mode & 0o777 == 0o700
    else { throw UnixSocketClient.Failure.unavailable }
    let fd = PlatformC.open(url.path + ".lock", O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw UnixSocketClient.Failure.unavailable }
    let lease = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw UnixSocketClient.Failure.unavailable }
    return lease
  }

  static func ownExecutable() throws -> String {
    guard let path = PlatformProcess.currentExecutablePath() else { throw UnixSocketClient.Failure.unavailable }
    return path
  }

  /// Kernel-verified same-UID and same-executable check (`LOCAL_PEERTOKEN` on macOS, `SO_PEERCRED` on Linux).
  static func trustedPeer(_ fd: Int32) -> Bool {
    #if os(macOS)
      var uid: uid_t = 0, gid: gid_t = 0, token = audit_token_t()
      var size = socklen_t(MemoryLayout.size(ofValue: token))
      guard getpeereid(fd, &uid, &gid) == 0, uid == geteuid(),
            getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0,
            size == MemoryLayout.size(ofValue: token) else { return false }
      var peer = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
      let count = UInt32(peer.count)
      let peerSize = proc_pidpath_audittoken(&token, &peer, count)
      guard peerSize > 0, let own = try? ownExecutable() else { return false }
      return peer.prefix { $0 != 0 }.elementsEqual(own.utf8)
    #elseif os(Linux)
      guard let cred = PlatformSocket.peerCredentials(fd), cred.uid == geteuid(),
            let peer = PlatformProcess.executablePath(pid: cred.pid),
            let own = try? ownExecutable()
      else { return false }
      return peer == own
    #else
      return false
    #endif
  }

  struct Reply: Sendable {
    let status: Int
    let body: Data
  }

  static func post(
    socketPath: String, path: String, headers: [String: String], body: Data, timeout: Int
  ) async throws -> Reply {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(with: Result {
          try send(socketPath: socketPath, path: path, headers: headers, body: body, timeout: timeout)
        })
      }
    }
  }

  /// `post` on the calling thread: blocks until the reply arrives or `timeout` seconds pass.
  static func send(
    socketPath: String, path: String, headers: [String: String], body: Data, timeout: Int
  ) throws -> Reply {
    let fd = PlatformC.socket(AF_UNIX, PlatformSocket.stream, 0)
    guard fd >= 0 else { throw UnixSocketClient.Failure.unavailable }
    defer { PlatformC.close(fd) }
    var time = timeval(tv_sec: timeout, tv_usec: 0)
    let size = socklen_t(MemoryLayout.size(ofValue: time))
    guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
          PlatformSocket.disableSigpipe(fd),
          setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &time, size) == 0,
          setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &time, size) == 0
    else { throw UnixSocketClient.Failure.unavailable }
    try UnixSocketClient.connect(fd, path: socketPath)
    return try exchange(fd, path: path, headers: headers, body: body)
  }

  static func exchange(
    _ fd: Int32, path: String, headers: [String: String], body: Data,
    verify: (Int32) -> Bool = trustedPeer
  ) throws -> Reply {
    guard verify(fd), let url = URL(string: "http://localhost" + path),
          body.count <= HookLimits.maxBodyBytes else { throw UnixSocketClient.Failure.unavailable }
    let bytes = try encode(url: url, headers: headers, body: body)
    try bytes.withUnsafeBytes { buffer in
      var offset = 0
      while offset < buffer.count {
        let n = PlatformSocket.sendNoSignal(fd, buffer.baseAddress?.advanced(by: offset), buffer.count - offset)
        if n < 0, errno == EINTR {
          continue
        }
        guard n > 0 else { throw UnixSocketClient.Failure.unavailable }
        offset += n
      }
    }
    _ = shutdown(fd, Int32(SHUT_WR))
    return try receive(fd)
  }

  #if canImport(CFNetwork)
    private static func encode(url: URL, headers: [String: String], body: Data) throws -> Data {
      let message = CFHTTPMessageCreateRequest(nil, "POST" as CFString, url as CFURL, kCFHTTPVersion1_0)
        .takeRetainedValue()
      for (name, value) in headers {
        guard !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
          throw UnixSocketClient.Failure.malformedReply
        }
        CFHTTPMessageSetHeaderFieldValue(message, name as CFString, value as CFString)
      }
      CFHTTPMessageSetHeaderFieldValue(message, "Content-Length" as CFString, String(body.count) as CFString)
      CFHTTPMessageSetHeaderFieldValue(message, "Connection" as CFString, "close" as CFString)
      CFHTTPMessageSetBody(message, body as CFData)
      guard let request = CFHTTPMessageCopySerializedMessage(message)?.takeRetainedValue() as Data? else {
        throw UnixSocketClient.Failure.unavailable
      }
      return request
    }

    private static func receive(_ fd: Int32) throws -> Reply {
      let response = CFHTTPMessageCreateEmpty(nil, false).takeRetainedValue()
      var buffer = [UInt8](repeating: 0, count: 8192)
      var total = 0
      while !isComplete(response) {
        let n = PlatformC.read(fd, &buffer, buffer.count)
        if n == 0 {
          break
        }
        if n < 0 {
          if errno == EINTR {
            continue
          }
          throw errno == EAGAIN || errno == EWOULDBLOCK
            ? UnixSocketClient.Failure.timedOut : UnixSocketClient.Failure.unavailable
        }
        total += n
        guard total <= HookLimits.maxBodyBytes, CFHTTPMessageAppendBytes(response, &buffer, n) else {
          throw UnixSocketClient.Failure.malformedReply
        }
      }
      guard CFHTTPMessageIsHeaderComplete(response) else { throw UnixSocketClient.Failure.malformedReply }
      let body = CFHTTPMessageCopyBody(response)?.takeRetainedValue() as Data? ?? Data()
      if let length = contentLength(response) {
        guard length == body.count else { throw UnixSocketClient.Failure.malformedReply }
      }
      return Reply(status: CFHTTPMessageGetResponseStatusCode(response), body: body)
    }

    private static func isComplete(_ response: CFHTTPMessage) -> Bool {
      guard CFHTTPMessageIsHeaderComplete(response) else { return false }
      let status = CFHTTPMessageGetResponseStatusCode(response)
      if status == 204 || status == 304 {
        return true
      }
      guard let length = contentLength(response) else { return false }
      let received = CFHTTPMessageCopyBody(response)?.takeRetainedValue() as Data?
      return (received?.count ?? 0) >= length
    }

    private static func contentLength(_ response: CFHTTPMessage) -> Int? {
      guard let value = CFHTTPMessageCopyHeaderFieldValue(response, "Content-Length" as CFString)?
        .takeRetainedValue() else { return nil }
      return Int(value as String) ?? -1
    }
  #else
    private static func encode(url: URL, headers: [String: String], body: Data) throws -> Data {
      let path = url.path.isEmpty ? "/" : url.path + (url.query.map { "?\($0)" } ?? "")
      var lines = ["POST \(path) HTTP/1.0", "Host: localhost"]
      for (name, value) in headers {
        guard !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { throw UnixSocketClient.Failure.malformedReply }
        lines.append("\(name): \(value)")
      }
      lines.append("Content-Length: \(body.count)")
      lines.append("Connection: close")
      var data = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
      data.append(body)
      return data
    }

    private struct ResponseHead {
      let end: Data.Index
      let status: Int
      let length: Int?
    }

    private static func isCompleteResponse(rawCount: Int, head: ResponseHead?) -> Bool {
      guard let head else { return false }
      if head.status == 204 || head.status == 304 {
        return true
      }
      return head.length.map { rawCount - head.end >= $0 } ?? false
    }

    private static func receive(_ fd: Int32) throws -> Reply {
      var raw = Data()
      var buffer = [UInt8](repeating: 0, count: 8192)
      let separator = Data("\r\n\r\n".utf8)
      var head: ResponseHead?
      while !isCompleteResponse(rawCount: raw.count, head: head) {
        let n = PlatformC.read(fd, &buffer, buffer.count)
        if n == 0 {
          break
        }
        if n < 0 {
          if errno == EINTR {
            continue
          }
          throw errno == EAGAIN || errno == EWOULDBLOCK
            ? UnixSocketClient.Failure.timedOut : UnixSocketClient.Failure.unavailable
        }
        guard raw.count + n <= HookLimits.maxBodyBytes else { throw UnixSocketClient.Failure.malformedReply }
        raw.append(contentsOf: buffer[0 ..< n])
        if head == nil, let range = raw.range(of: separator) {
          let parsed = try parseResponseHead(raw[..<range.lowerBound])
          head = ResponseHead(end: range.upperBound, status: parsed.status, length: parsed.contentLength)
        }
      }
      guard let head else { throw UnixSocketClient.Failure.malformedReply }
      let body = Data(raw[head.end...])
      guard head.length == nil || head.length == body.count else { throw UnixSocketClient.Failure.malformedReply }
      return Reply(status: head.status, body: body)
    }

    private static func parseResponseHead(_ bytes: Data) throws -> (status: Int, contentLength: Int?) {
      guard let text = String(data: bytes, encoding: .utf8) else { throw UnixSocketClient.Failure.malformedReply }
      let lines = text.split(separator: "\r\n", omittingEmptySubsequences: false)
      guard let first = lines.first,
            let status = first.split(separator: " ").dropFirst().first.flatMap({ Int($0) })
      else { throw UnixSocketClient.Failure.malformedReply }
      var length: Int?
      for line in lines.dropFirst() {
        let lower = line.lowercased()
        if lower.hasPrefix("content-length:") {
          let value = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
          length = Int(value) ?? -1
        }
      }
      return (status, length)
    }
  #endif
}
