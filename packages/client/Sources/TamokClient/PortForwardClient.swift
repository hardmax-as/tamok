import Dispatch
import Foundation
import Network
import Observation
import Synchronization
import TamokProtocol

/// Connection target for opening authenticated `/v1/tunnels/tcp` WebSockets to a paired host (`TAM-245`).
public nonisolated struct PortForwardEndpoint: Equatable, Hashable, Sendable {
  public let hostId: String
  public let hostName: String
  public let tunnelURL: URL
  public let token: String

  public init(hostId: String, hostName: String, tunnelURL: URL, token: String) {
    self.hostId = hostId
    self.hostName = hostName
    self.tunnelURL = tunnelURL
    self.token = token
  }

  public init(record: HostRecord) {
    self.init(
      hostId: record.id, hostName: record.name, tunnelURL: Self.tunnelURL(for: record.endpoint), token: record.token
    )
  }

  public static func tunnelURL(for endpoint: HostEndpoint) -> URL {
    endpoint.webSocketURL.deletingLastPathComponent().appending(path: "tunnels/tcp")
  }
}

/// One user-initiated loopback TCP port forward (`TAM-245`).
public nonisolated struct ActivePortForward: Identifiable, Equatable, Hashable, Sendable {
  public enum Status: Equatable, Hashable, Sendable {
    case connecting, active, failed(String), closed
  }

  public let id: UUID
  public let hostId: String
  public let hostName: String
  public let sessionId: String
  public let remoteHost: String
  public let remotePort: Int
  public let localPort: Int
  public let processName: String?
  public var status: Status

  public init(
    id: UUID = UUID(), hostId: String, hostName: String, sessionId: String, remoteHost: String,
    remotePort: Int, localPort: Int, processName: String? = nil, status: Status = .connecting
  ) {
    self.id = id
    self.hostId = hostId
    self.hostName = hostName
    self.sessionId = sessionId
    self.remoteHost = remoteHost
    self.remotePort = remotePort
    self.localPort = localPort
    self.processName = processName
    self.status = status
  }

  public var isActive: Bool {
    status == .active || status == .connecting
  }

  public var localURL: URL? {
    ResourceText.localURL(port: localPort)
  }

  public var localURLString: String {
    "http://127.0.0.1:\(localPort)"
  }
}

/// Abstract WebSocket connection for `/v1/tunnels/tcp`, replaced in client tests to avoid real servers.
public nonisolated protocol TunnelWebSocketConnection: Sendable {
  func sendText(_ text: String) async throws
  func sendBinary(_ data: Data) async throws
  func receive() async throws -> TunnelWebSocketMessage
  func close() async
}

public nonisolated enum TunnelWebSocketMessage: Equatable, Sendable {
  case text(String)
  case binary(Data)
}

public nonisolated protocol TunnelWebSocketFactory: Sendable {
  func open(endpoint: PortForwardEndpoint) async throws -> any TunnelWebSocketConnection
}

/// Production `URLSessionWebSocketTask` factory for `/v1/tunnels/tcp`.
public nonisolated struct URLSessionTunnelFactory: TunnelWebSocketFactory {
  private let session: URLSession

  public init(session: URLSession = .shared) {
    self.session = session
  }

  public func open(endpoint: PortForwardEndpoint) async throws -> any TunnelWebSocketConnection {
    var request = URLRequest(url: endpoint.tunnelURL, timeoutInterval: 10)
    request.setValue("Bearer \(endpoint.token)", forHTTPHeaderField: "Authorization")
    let task = session.webSocketTask(with: request)
    task.maximumMessageSize = PortForwardLimits.maxFrameBytes * 2
    task.resume()
    return URLSessionTunnelConnection(task: task)
  }
}

private final nonisolated class URLSessionTunnelConnection: TunnelWebSocketConnection {
  private let task: URLSessionWebSocketTask
  init(task: URLSessionWebSocketTask) {
    self.task = task
  }

  func sendText(_ text: String) async throws {
    try await task.send(.string(text))
  }

  func sendBinary(_ data: Data) async throws {
    try await task.send(.data(data))
  }

  func close() async {
    task.cancel(with: .normalClosure, reason: nil)
  }

  func receive() async throws -> TunnelWebSocketMessage {
    switch try await task.receive() {
    case let .string(text): .text(text)
    case let .data(data): .binary(data)
    @unknown default: throw URLError(.cannotDecodeRawData)
    }
  }
}

/// Manages explicit user-initiated local loopback TCP listeners bridged to a paired host's `/v1/tunnels/tcp`
/// (`TAM-245`). Never auto-forwards ports; binds strictly to `127.0.0.1` only.
@Observable
public final class PortForwardManager {
  public private(set) var forwards: [ActivePortForward] = []
  private let socketFactory: any TunnelWebSocketFactory
  private let verifyOnOpen: Bool
  @ObservationIgnored private var listeners: [UUID: LoopbackForwardListener] = [:]

  public init(socketFactory: any TunnelWebSocketFactory = URLSessionTunnelFactory(), verifyOnOpen: Bool = true) {
    self.socketFactory = socketFactory
    self.verifyOnOpen = verifyOnOpen
  }

  public var activeForwards: [ActivePortForward] {
    forwards.filter(\.isActive)
  }

  /// Opens (or reuses) a loopback forward on `127.0.0.1` for an explicit user click/tap.
  @discardableResult
  public func openForward(
    endpoint: PortForwardEndpoint, sessionId: String, port: ListeningPort, preferredLocalPort: Int? = nil
  ) async -> ActivePortForward {
    let targetHost = port.targetLoopbackHost
    if let existing = forwards.first(where: {
      $0.isActive && $0.hostId == endpoint.hostId && $0.remoteHost == targetHost && $0.remotePort == port.port
    }) {
      return existing
    }
    guard let validated = PortForwardRequest(host: targetHost, port: port.port, sessionId: sessionId).validated() else {
      return recordFailure(endpoint, sessionId, port, "Refused invalid or non-loopback target port.")
    }
    guard activeForwards.count < PortForwardLimits.maxConcurrentTunnelsPerDevice else {
      return recordFailure(
        endpoint, sessionId, port,
        "At most \(PortForwardLimits.maxConcurrentTunnelsPerDevice) active forwards are allowed."
      )
    }
    if verifyOnOpen, let error = await probeRemoteTunnel(endpoint: endpoint, request: validated) {
      return recordFailure(endpoint, sessionId, port, error)
    }
    do {
      let bound = try await LoopbackForwardListener.start(
        preferredPort: preferredLocalPort, endpoint: endpoint, request: validated, factory: socketFactory
      )
      let forward = ActivePortForward(
        id: bound.id, hostId: endpoint.hostId, hostName: endpoint.hostName, sessionId: sessionId,
        remoteHost: validated.host, remotePort: validated.port, localPort: bound.localPort,
        processName: port.processName, status: .active
      )
      listeners[bound.id] = bound
      forwards.append(forward)
      return forward
    } catch {
      return recordFailure(endpoint, sessionId, port, "Could not bind 127.0.0.1: \(error.localizedDescription)")
    }
  }

  public func close(id: UUID) {
    listeners.removeValue(forKey: id)?.stop()
    forwards.removeAll { $0.id == id }
  }

  public func closeAll() {
    listeners.values.forEach { $0.stop() }
    listeners.removeAll()
    forwards.removeAll()
  }

  private func recordFailure(
    _ endpoint: PortForwardEndpoint, _ sessionId: String, _ port: ListeningPort, _ message: String
  ) -> ActivePortForward {
    let failed = ActivePortForward(
      hostId: endpoint.hostId, hostName: endpoint.hostName, sessionId: sessionId,
      remoteHost: port.targetLoopbackHost, remotePort: port.port, localPort: 0,
      processName: port.processName, status: .failed(message)
    )
    forwards.removeAll { !$0.isActive && $0.hostId == endpoint.hostId && $0.remotePort == port.port }
    forwards.append(failed)
    return failed
  }

  private func probeRemoteTunnel(endpoint: PortForwardEndpoint, request: PortForwardRequest) async -> String? {
    do {
      let socket = try await socketFactory.open(endpoint: endpoint)
      defer { Task { await socket.close() } }
      let payload = try String(bytes: WireCoding.wireEncoder().encode(request), encoding: .utf8) ?? ""
      try await socket.sendText(payload)
      guard case let .text(replyText) = try await socket.receive(),
            let reply = try? WireCoding.decoder().decode(PortForwardReply.self, from: Data(replyText.utf8))
      else { return "Unexpected tunnel handshake response from \(endpoint.hostName)." }
      return reply.ok ? nil : (reply.error ?? "Host refused port forward.")
    } catch {
      return WriteGate.refusal(error) ?? "Could not reach \(endpoint.hostName) tunnel: \(error.localizedDescription)"
    }
  }
}

/// Loopback-only `127.0.0.1` TCP listener forwarding each accepted local connection over `/v1/tunnels/tcp`.
private final nonisolated class LoopbackForwardListener: Sendable {
  let id = UUID()
  let localPort: Int
  private let listener: NWListener
  private let activeTasks = Mutex<[UUID: Task<Void, Never>]>([:])

  private init(listener: NWListener, localPort: Int) {
    self.listener = listener
    self.localPort = localPort
  }

  static func start(
    preferredPort: Int?, endpoint: PortForwardEndpoint,
    request: PortForwardRequest, factory: any TunnelWebSocketFactory
  ) async throws -> LoopbackForwardListener {
    let candidates: [NWEndpoint.Port] = if let p = preferredPort, (1024 ... 65535).contains(p),
                                           let nwPort = NWEndpoint.Port(rawValue: UInt16(p))
    {
      [nwPort, .any]
    } else {
      [.any]
    }
    var lastError: any Error = URLError(.cannotOpenFile)
    for port in candidates {
      do {
        return try await bind(port: port, endpoint: endpoint, request: request, factory: factory)
      } catch {
        lastError = error
      }
    }
    throw lastError
  }

  private static func bind(
    port: NWEndpoint.Port, endpoint: PortForwardEndpoint,
    request: PortForwardRequest, factory: any TunnelWebSocketFactory
  ) async throws -> LoopbackForwardListener {
    let params = NWParameters.tcp
    params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
    let listener = try NWListener(using: params)
    let queue = DispatchQueue(label: "tamok.client.forward.\(request.port)", qos: .userInitiated)
    let holder = Mutex<LoopbackForwardListener?>(nil)
    listener.newConnectionHandler = { connection in
      connection.start(queue: queue)
      guard let owner = holder.withLock({ $0 }) else {
        connection.cancel()
        return
      }
      owner.accept(connection: connection, endpoint: endpoint, request: request, factory: factory)
    }
    let boundPort: Int = try await withCheckedThrowingContinuation { continuation in
      let resumed = Mutex(false)
      listener.stateUpdateHandler = { state in
        switch state {
        case .ready:
          guard resumed.withLock({ defer { $0 = true }; return !$0 }) else { return }
          listener.stateUpdateHandler = nil
          continuation.resume(returning: Int(listener.port?.rawValue ?? 0))
        case let .failed(error):
          guard resumed.withLock({ defer { $0 = true }; return !$0 }) else { return }
          listener.stateUpdateHandler = nil
          listener.cancel()
          continuation.resume(throwing: error)
        default: break
        }
      }
      listener.start(queue: queue)
    }
    let instance = LoopbackForwardListener(listener: listener, localPort: boundPort)
    holder.withLock { $0 = instance }
    return instance
  }

  private func accept(
    connection: NWConnection, endpoint: PortForwardEndpoint,
    request: PortForwardRequest, factory: any TunnelWebSocketFactory
  ) {
    let connID = UUID()
    let task = Task { [weak self] in
      defer {
        connection.cancel()
        _ = self?.activeTasks.withLock { $0.removeValue(forKey: connID) }
      }
      await Self.bridge(connection: connection, endpoint: endpoint, request: request, factory: factory)
    }
    activeTasks.withLock { $0[connID] = task }
  }

  private static func bridge(
    connection: NWConnection, endpoint: PortForwardEndpoint,
    request: PortForwardRequest, factory: any TunnelWebSocketFactory
  ) async {
    guard let socket = try? await factory.open(endpoint: endpoint) else { return }
    defer { Task { await socket.close() } }
    guard let encoded = try? WireCoding.wireEncoder().encode(request),
          let text = String(bytes: encoded, encoding: .utf8),
          await (try? socket.sendText(text)) != nil,
          case let .text(replyText)? = try? await socket.receive(),
          let reply = try? WireCoding.decoder().decode(PortForwardReply.self, from: Data(replyText.utf8)),
          reply.ok
    else { return }
    await withTaskGroup(of: Void.self) { group in
      group.addTask {
        while !Task.isCancelled, let data = try? await Self.readLocal(connection), !data.isEmpty {
          if await (try? socket.sendBinary(data)) == nil {
            break
          }
        }
        await socket.close()
      }
      group.addTask {
        while !Task.isCancelled, let msg = try? await socket.receive() {
          if case let .binary(data) = msg, !data.isEmpty, await (try? Self.writeLocal(connection, data: data)) == nil {
            break
          }
        }
        connection.cancel()
      }
      await group.waitForAll()
    }
  }

  private static func readLocal(_ connection: NWConnection) async throws -> Data {
    try await withCheckedThrowingContinuation { cont in
      let done = Mutex(false)
      connection.receive(minimumIncompleteLength: 1, maximumLength: PortForwardLimits.maxFrameBytes) { d, _, eof, err in
        guard done.withLock({ defer { $0 = true }; return !$0 }) else { return }
        if let d, !d.isEmpty {
          cont.resume(returning: d)
        } else if eof {
          cont.resume(returning: Data())
        } else if let err {
          cont.resume(throwing: err)
        } else {
          cont.resume(returning: Data())
        }
      }
    }
  }

  private static func writeLocal(_ connection: NWConnection, data: Data) async throws {
    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, any Error>) in
      let done = Mutex(false)
      connection.send(content: data, completion: .contentProcessed { err in
        guard done.withLock({ defer { $0 = true }; return !$0 }) else { return }
        if let err {
          cont.resume(throwing: err)
        } else {
          cont.resume()
        }
      })
    }
  }

  func stop() {
    listener.cancel()
    let tasks = activeTasks.withLock { current -> [Task<Void, Never>] in
      defer { current.removeAll() }
      return Array(current.values)
    }
    tasks.forEach { $0.cancel() }
  }
}
