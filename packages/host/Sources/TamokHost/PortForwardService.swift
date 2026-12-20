import Dispatch
import Foundation
import Synchronization
import TamokProtocol
#if canImport(Network)
  import Network
#endif

/// Errors returned while validating or opening a `/v1/tunnels/tcp` loopback tunnel (`TAM-245`).
public enum PortForwardError: Error, Equatable, Sendable {
  case invalidTarget
  case portNotAllowed
  case tunnelLimitReached
  case connectFailed(String)
  case closed

  public var message: String {
    switch self {
    case .invalidTarget:
      "Only numeric loopback targets (127.0.0.1 or ::1) and ports 1–65535 are allowed."
    case .portNotAllowed:
      "Port is not advertised by an active session or is reserved by the host."
    case .tunnelLimitReached:
      "Too many open port forwards for this device (limit \(PortForwardLimits.maxConcurrentTunnelsPerDevice))."
    case let .connectFailed(detail):
      detail
    case .closed:
      "The tunnel closed."
    }
  }

  public var closeReason: PortForwardCloseReason {
    switch self {
    case .invalidTarget, .portNotAllowed: .invalidTarget
    case .tunnelLimitReached: .tunnelLimitReached
    case .connectFailed: .connectFailed
    case .closed: .peerClosed
    }
  }
}

/// One bidirectional raw byte stream to a loopback TCP server on the host (`TAM-245`).
public protocol LoopbackTCPStream: Sendable {
  /// Reads up to `maxLength` bytes; returns empty `Data()` on clean TCP EOF.
  func read(maxLength: Int) async throws -> Data
  /// Writes raw bytes to the loopback TCP socket.
  func write(_ data: Data) async throws
  /// Sends TCP write-side half-close (FIN) so the peer sees EOF while remaining response bytes still drain.
  func closeWrite() async
  /// Closes the TCP connection immediately (idempotent).
  func close() async
}

/// Dialer abstraction so `PortForwardService` can be unit-tested deterministically without sockets.
public protocol LoopbackTCPConnector: Sendable {
  func connect(host: String, port: Int, timeout: Duration) async throws(PortForwardError) -> any LoopbackTCPStream
}

#if canImport(Network)
  public typealias DefaultLoopbackTCPConnector = NWLoopbackTCPConnector

  /// Production loopback-only TCP dialer built on Apple's `Network.framework`.
  /// Structurally refuses any host other than numeric `"127.0.0.1"` or `"::1"` (zero DNS resolution).
  public struct NWLoopbackTCPConnector: LoopbackTCPConnector {
    public init() {}

    public func connect(
      host: String,
      port: Int,
      timeout: Duration
    ) async throws(PortForwardError) -> any LoopbackTCPStream {
      let (endpointHost, nwPort) = try Self.resolveEndpoint(host: host, port: port)

      let queue = DispatchQueue(label: "tamok.port-forward.\(port)", qos: .userInitiated)
      let connection = NWConnection(host: endpointHost, port: nwPort, using: .tcp)
      let result: Result<Void, PortForwardError> = await withCheckedContinuation { continuation in
        let once = OneShot<Result<Void, PortForwardError>>(continuation)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.dispatchInterval(timeout))
        timer.setEventHandler {
          connection.cancel()
          once.resume(.failure(.connectFailed("Timed out connecting to \(host):\(port).")))
        }
        timer.resume()

        connection.stateUpdateHandler = { state in
          switch state {
          case .ready:
            timer.cancel()
            connection.stateUpdateHandler = nil
            once.resume(.success(()))
          case let .failed(error):
            timer.cancel()
            connection.stateUpdateHandler = nil
            connection.cancel()
            once
              .resume(.failure(.connectFailed("Could not connect to \(host):\(port) (\(error.localizedDescription)).")))
          case .cancelled:
            timer.cancel()
            connection.stateUpdateHandler = nil
            once.resume(.failure(.connectFailed("Connection to \(host):\(port) was cancelled.")))
          default:
            break
          }
        }
        connection.start(queue: queue)
      }

      switch result {
      case .success:
        return NWLoopbackTCPStream(connection: connection)
      case let .failure(error):
        throw error
      }
    }

    private static func resolveEndpoint(
      host: String, port: Int
    ) throws(PortForwardError) -> (NWEndpoint.Host, NWEndpoint.Port) {
      let endpointHost: NWEndpoint.Host
      switch host {
      case "127.0.0.1": endpointHost = .ipv4(.loopback)
      case "::1": endpointHost = .ipv6(.loopback)
      default: throw .invalidTarget
      }
      guard (1 ... 65535).contains(port), let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
        throw .invalidTarget
      }
      return (endpointHost, nwPort)
    }

    private static func dispatchInterval(_ duration: Duration) -> DispatchTimeInterval {
      let parts = duration.components
      let millis = Int(parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000)
      return .milliseconds(max(1, millis))
    }
  }

  /// `LoopbackTCPStream` backed by an established `NWConnection`.
  final class NWLoopbackTCPStream: LoopbackTCPStream {
    private let connection: NWConnection
    private let closed = Mutex(false)

    init(connection: NWConnection) {
      self.connection = connection
    }

    func read(maxLength: Int) async throws -> Data {
      guard !closed.withLock({ $0 }) else { return Data() }
      let limit = max(1, min(maxLength, PortForwardLimits.maxFrameBytes))
      return try await withCheckedThrowingContinuation { continuation in
        let once = OneShot<Result<Data, any Error>>(continuation)
        connection.receive(minimumIncompleteLength: 1, maximumLength: limit) { data, _, isComplete, error in
          if let data, !data.isEmpty {
            once.resume(.success(data))
          } else if isComplete {
            once.resume(.success(Data()))
          } else if let error {
            once.resume(.failure(error))
          } else {
            once.resume(.success(Data()))
          }
        }
      }
    }

    func write(_ data: Data) async throws {
      guard !data.isEmpty else { return }
      guard !closed.withLock({ $0 }) else { throw PortForwardError.closed }
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
        let once = OneShot<Result<Void, any Error>>(continuation)
        connection.send(content: data, completion: .contentProcessed { error in
          if let error {
            once.resume(.failure(error))
          } else {
            once.resume(.success(()))
          }
        })
      }
    }

    func closeWrite() async {
      guard !closed.withLock({ $0 }) else { return }
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let once = OneShot<Void>(continuation)
        connection.send(
          content: nil,
          contentContext: .finalMessage,
          isComplete: true,
          completion: .contentProcessed { _ in
            once.resume(())
          }
        )
      }
    }

    func close() async {
      let shouldCancel = closed.withLock { state -> Bool in
        defer { state = true }
        return !state
      }
      if shouldCancel {
        connection.cancel()
      }
    }

    deinit {
      if !closed.withLock({ $0 }) {
        connection.cancel()
      }
    }
  }
#endif

/// Manages concurrent per-device tunnel limits and loopback-only TCP connection creation (`TAM-245`).
/// Never opens tunnels automatically; only responds to explicit authenticated client requests.
public actor PortForwardService {
  public struct OpenedTunnel: Sendable {
    public let id: UUID
    public let target: PortForwardRequest
    public let stream: any LoopbackTCPStream
  }

  public typealias PortAllowance = @Sendable (_ port: Int, _ sessionId: String?) async -> Bool
  public typealias ReservedPorts = @Sendable () -> Set<Int>

  public let maxConcurrentPerDevice: Int
  public let idleTimeout: Duration
  public let connectTimeout: Duration
  public let halfCloseDrainTimeout: Duration
  private let connector: any LoopbackTCPConnector
  private let reservedPorts: ReservedPorts
  private let isPortAllowed: PortAllowance
  private var activeByDevice: [String: Set<UUID>] = [:]

  public init(
    maxConcurrentPerDevice: Int = PortForwardLimits.maxConcurrentTunnelsPerDevice,
    idleTimeout: Duration = .seconds(PortForwardLimits.defaultIdleTimeoutSeconds),
    connectTimeout: Duration = .seconds(5),
    halfCloseDrainTimeout: Duration = .seconds(5),
    connector: any LoopbackTCPConnector = DefaultLoopbackTCPConnector(),
    reservedPorts: @escaping ReservedPorts = { [] },
    isPortAllowed: @escaping PortAllowance = { _, _ in false }
  ) {
    self.maxConcurrentPerDevice = max(1, maxConcurrentPerDevice)
    self.idleTimeout = idleTimeout
    self.connectTimeout = connectTimeout
    self.halfCloseDrainTimeout = halfCloseDrainTimeout
    self.connector = connector
    self.reservedPorts = reservedPorts
    self.isPortAllowed = isPortAllowed
  }

  public func activeCount(for deviceId: String) -> Int {
    activeByDevice[deviceId]?.count ?? 0
  }

  /// Validates the loopback target against reserved and live-advertised ports, reserves a slot, and dials loopback.
  public func open(
    request: PortForwardRequest,
    deviceId: String
  ) async throws(PortForwardError) -> OpenedTunnel {
    guard let valid = request.validated() else {
      throw .invalidTarget
    }
    guard !reservedPorts().contains(valid.port),
          await isPortAllowed(valid.port, valid.sessionId)
    else {
      throw .portNotAllowed
    }
    var slots = activeByDevice[deviceId, default: []]
    guard slots.count < maxConcurrentPerDevice else {
      throw .tunnelLimitReached
    }
    let id = UUID()
    slots.insert(id)
    activeByDevice[deviceId] = slots

    do {
      let stream = try await connector.connect(host: valid.host, port: valid.port, timeout: connectTimeout)
      return OpenedTunnel(id: id, target: valid, stream: stream)
    } catch {
      release(id: id, deviceId: deviceId)
      throw error
    }
  }

  public func release(id: UUID, deviceId: String) {
    guard var slots = activeByDevice[deviceId] else { return }
    slots.remove(id)
    activeByDevice[deviceId] = slots.isEmpty ? nil : slots
  }
}

/// Thread-safe one-shot resumption wrapper for `NWConnection` callbacks.
private final class OneShot<Value: Sendable>: Sendable {
  private let lock = Mutex<(@Sendable (Value) -> Void)?>(nil)

  init(_ continuation: CheckedContinuation<Value, Never>) {
    lock.withLock { $0 = { value in continuation.resume(returning: value) } }
  }

  init<Success>(_ continuation: CheckedContinuation<Success, any Error>) where Value == Result<Success, any Error> {
    lock.withLock { $0 = { result in continuation.resume(with: result) } }
  }

  func resume(_ value: Value) {
    let handler = lock.withLock { current -> (@Sendable (Value) -> Void)? in
      defer { current = nil }
      return current
    }
    handler?(value)
  }
}
