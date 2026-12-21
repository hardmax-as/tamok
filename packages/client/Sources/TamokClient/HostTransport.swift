import Foundation
import Network
import TamokProtocol

/// One connection attempt to a host: connect, then exchange frames until it fails or is closed.
/// `HostConnection` makes a fresh transport for every attempt.
public nonisolated protocol HostTransport: Sendable {
  func connect() async throws(ConnectionError)
  func send(_ frame: ClientFrame) async throws(ConnectionError)
  /// The next frame. Throws `.closed` after `close()`; throws `.undecodableFrame` for a frame this
  /// version cannot read (the caller skips it and keeps receiving).
  func receive() async throws(ConnectionError) -> ServerFrame
  func receiveUpdate() async throws(ConnectionError) -> (frame: ServerFrame, partial: Bool)
  func close() async
}

public extension HostTransport {
  func receiveUpdate() async throws(ConnectionError) -> (frame: ServerFrame, partial: Bool) {
    try await (receive(), false)
  }
}

/// A `HostTransport` over `URLSessionWebSocketTask`: `wss://<host>/v1/ws`, `Authorization: Bearer`.
public actor WebSocketTransport: HostTransport {
  private let url: URL
  private let token: String
  private let session: URLSession
  private var task: URLSessionWebSocketTask?
  private var closedByClient = false

  public init(endpoint: HostEndpoint, token: String, session: URLSession = .shared) {
    url = endpoint.webSocketURL
    self.token = token
    self.session = session
  }

  public func connect() async throws(ConnectionError) {
    closedByClient = false
    var request = URLRequest(url: url, timeoutInterval: 15)
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    let task = session.webSocketTask(with: request)
    // Leave headroom over the host's cap so a slightly larger frame is skipped, not fatal.
    task.maximumMessageSize = WireLimits.maxFrameBytes * 2
    task.resume()
    self.task = task
  }

  public func send(_ frame: ClientFrame) async throws(ConnectionError) {
    guard let task else {
      throw .notConnected
    }
    let data: Data
    do {
      data = try WireCoding.wireEncoder().encode(frame)
    } catch {
      throw .transport("encoding failed")
    }
    guard let text = String(bytes: data, encoding: .utf8) else {
      throw .transport("encoding failed")
    }
    do {
      try await task.send(.string(text))
    } catch {
      throw mapError(error, task: task)
    }
  }

  public func receive() async throws(ConnectionError) -> ServerFrame {
    let update = try await receiveUpdate()
    if update.partial, case let .transcript(sessionId, _, _) = update.frame {
      throw .damagedTranscript(sessionId: sessionId)
    }
    if update.partial, case .transcriptPage = update.frame {
      throw .undecodableFrame
    }
    return update.frame
  }

  public func receiveUpdate() async throws(ConnectionError) -> (frame: ServerFrame, partial: Bool) {
    guard let task else {
      throw .notConnected
    }
    let message: URLSessionWebSocketTask.Message
    do {
      message = try await task.receive()
    } catch {
      throw mapError(error, task: task)
    }
    let data: Data
    switch message {
    case let .string(text):
      data = Data(text.utf8)
    case let .data(bytes):
      data = bytes
    @unknown default:
      throw .undecodableFrame
    }
    if data.count <= WireLimits.maxFrameBytes,
       let frame = try? WireCoding.decoder().decode(ServerFrame.self, from: data)
    {
      return (frame, false)
    }
    // A transcript frame keeps what can be read, or names its session (TAM-179, TranscriptSalvage.swift).
    switch TranscriptSalvage.outcome(data) {
    case let .partial(frame): return (frame, true)
    case let .damaged(sessionId): throw .damagedTranscript(sessionId: sessionId)
    case nil: throw data.count > WireLimits.maxFrameBytes ? .frameTooLarge : .undecodableFrame
    }
  }

  public func close() async {
    closedByClient = true
    task?.cancel(with: .goingAway, reason: nil)
    task = nil
  }

  private func mapError(_ error: any Error, task: URLSessionWebSocketTask) -> ConnectionError {
    Self.mapError(
      error,
      httpStatus: (task.response as? HTTPURLResponse)?.statusCode,
      closeCode: task.closeCode,
      closeReason: task.closeReason,
      closedByClient: closedByClient
    )
  }

  /// Maps a transport failure without leaking host URLs or session contents.
  nonisolated static func mapError(
    _ error: any Error,
    httpStatus: Int?,
    closeCode: URLSessionWebSocketTask.CloseCode,
    closeReason: Data?,
    closedByClient: Bool
  ) -> ConnectionError {
    if httpStatus == 401 || httpStatus == 403 {
      return .unauthorized
    }
    if closedByClient {
      return .closed
    }
    if closeCode == .policyViolation, closeReason == Data(ConnectionCloseReason.unpaired.utf8) {
      return .unauthorized
    }
    if let reason = abnormalCloseReason(code: closeCode, reason: closeReason) {
      return .transport(reason)
    }
    if closeCode == .normalClosure || closeCode == .goingAway {
      return .closed
    }
    if let urlError = error as? URLError {
      return urlError.code == .cancelled ? .closed : .transport(urlError.code.shortReason)
    }
    if error is CancellationError {
      return .closed
    }
    return mapPlatformError(error)
  }

  private nonisolated static func abnormalCloseReason(
    code: URLSessionWebSocketTask.CloseCode,
    reason: Data?
  ) -> String? {
    guard code != .invalid, code != .normalClosure, code != .goingAway else {
      return nil
    }
    if let detail = sanitizeCloseReason(reason) {
      return "closed (\(code.rawValue): \(detail))"
    }
    return "closed (\(code.rawValue))"
  }

  private nonisolated static func sanitizeCloseReason(_ data: Data?) -> String? {
    guard let data, !data.isEmpty, let text = String(bytes: data, encoding: .utf8) else {
      return nil
    }
    var cleaned = ""
    var previousSpace = true
    for scalar in text.unicodeScalars {
      if scalar.value >= 0x20, scalar.value <= 0x7E {
        let isSpace = scalar == " "
        if isSpace, previousSpace {
          continue
        }
        cleaned.unicodeScalars.append(scalar)
        previousSpace = isSpace
      } else if !previousSpace {
        cleaned.append(" ")
        previousSpace = true
      }
      if cleaned.count >= 60 {
        break
      }
    }
    let trimmed = cleaned.trimmingCharacters(in: .whitespaces)
    return trimmed.isEmpty ? nil : String(trimmed.prefix(60))
  }

  private nonisolated static func mapPlatformError(_ error: any Error) -> ConnectionError {
    if let nwError = error as? NWError {
      return mapNWError(nwError)
    }
    let nsError = error as NSError
    if nsError.domain == NSCocoaErrorDomain, nsError.code == NSUserCancelledError {
      return .closed
    }
    switch nsError.domain {
    case NSPOSIXErrorDomain: return .transport(posixReason(code: Int32(nsError.code)))
    case "kCFErrorDomainCFNetwork": return .transport("network error \(nsError.code)")
    case "kNWErrorDomainDNS": return .transport("DNS error \(nsError.code)")
    case "kNWErrorDomainTLS": return .transport("TLS error \(nsError.code)")
    default: return .transport("transport error \(nsError.code)")
    }
  }

  private nonisolated static func mapNWError(_ nwError: NWError) -> ConnectionError {
    switch nwError {
    case let .posix(code): .transport(posixReason(code: code.rawValue))
    case let .dns(code): .transport("DNS error \(code)")
    case let .tls(status): .transport("TLS error \(status)")
    case .wifiAware: .transport("Wi-Fi Aware error")
    @unknown default: .transport("network error")
    }
  }

  private nonisolated static func posixReason(code: Int32) -> String {
    switch code {
    case ECONNRESET: "connection reset"
    case ETIMEDOUT: "timed out"
    case EPIPE: "broken pipe"
    case ENOTCONN: "socket not connected"
    case ECONNABORTED: "connection aborted"
    case ECONNREFUSED: "connection refused"
    case ENETDOWN, ENETUNREACH, EHOSTUNREACH, EHOSTDOWN: "network unreachable"
    default: "socket error \(code)"
    }
  }
}

/// An async FIFO of results: `receive()` suspends until something is pushed or the queue is closed.
/// Used by in-process transports (demo, tests).
public actor FrameQueue<Element: Sendable> {
  private var buffer: [Element] = []
  private var waiters: [CheckedContinuation<Element?, Never>] = []
  private var isClosed = false

  public init() {}

  public func push(_ element: Element) {
    guard !isClosed else {
      return
    }
    if waiters.isEmpty {
      buffer.append(element)
    } else {
      waiters.removeFirst().resume(returning: element)
    }
  }

  /// The next element, or nil once closed.
  public func next() async -> Element? {
    if !buffer.isEmpty {
      return buffer.removeFirst()
    }
    if isClosed {
      return nil
    }
    return await withCheckedContinuation { waiters.append($0) }
  }

  public func close() {
    isClosed = true
    buffer.removeAll()
    for waiter in waiters {
      waiter.resume(returning: nil)
    }
    waiters.removeAll()
  }
}
