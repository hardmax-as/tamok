import Foundation
import Network
import Synchronization

public nonisolated enum HostLinkQuality: Sendable {
  case unknown, poor, moderate, good

  public var label: String? {
    switch self {
    case .unknown: nil
    case .poor: "Poor link"
    case .moderate: "Moderate link"
    case .good: "Good link"
    }
  }
}

public nonisolated struct HostNetworkPath: Sendable {
  enum Route: Equatable, Sendable {
    case unavailable
    case available(interfaces: [String], gateways: [String])
  }

  let route: Route
  let quality: HostLinkQuality

  init(route: Route, quality: HostLinkQuality) {
    self.route = route
    self.quality = quality
  }

  private init(primary: NWPath, tunnels: NWPath) {
    let active = primary.availableInterfaces.filter { primary.usesInterfaceType($0.type) }
    let virtual = tunnels.status == .satisfied ? tunnels.availableInterfaces.filter { $0.type == .other } : []
    let interfaces = Set((active + virtual).map { "\($0.name)#\($0.index)" }).sorted()
    route = primary.status == .unsatisfied ? .unavailable :
      .available(interfaces: interfaces, gateways: primary.gateways.map(String.init(describing:)).sorted())
    quality = switch primary.linkQuality {
    case .minimal: .poor
    case .moderate: .moderate
    case .good: .good
    default: .unknown
    }
  }

  /// The default route can stay on Wi-Fi while a tunnel interface appears or disappears.
  public static func systemUpdates() -> AsyncStream<Self> {
    let monitor = NWPathMonitor()
    let tunnels = NWPathMonitor(requiredInterfaceType: .other)
    let queue = DispatchQueue(label: "tamok.host.path")
    let paths = Mutex<(primary: NWPath?, tunnels: NWPath?)>((nil, nil))
    return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { stream in
      let update: @Sendable (NWPath, Bool) -> Void = { path, scoped in
        let latest = paths.withLock { pair in
          if scoped {
            pair.tunnels = path
          } else {
            pair.primary = path
          }
          return pair
        }
        if let primary = latest.primary, let scoped = latest.tunnels {
          stream.yield(Self(primary: primary, tunnels: scoped))
        }
      }
      stream.onTermination = { _ in
        monitor.cancel()
        tunnels.cancel()
      }
      monitor.pathUpdateHandler = { update($0, false) }
      tunnels.pathUpdateHandler = { update($0, true) }
      monitor.start(queue: queue)
      tunnels.start(queue: queue)
    }
  }
}

extension HostConnection {
  struct PathObservation {
    let updates: (@Sendable () -> AsyncStream<HostNetworkPath>)?
    var monitoring: Task<Void, Never>?
    var debounce: Task<Void, Never>?
    var latest: HostNetworkPath.Route?
    /// The route the current socket was opened on (`beginHandshake`, `restartConnection`). Its first frame leaves
    /// it alone: that frame can arrive on the old route while a route change waits out its debounce.
    var connectedRoute: HostNetworkPath.Route?
    // One reachable route change can interrupt backoff until a socket receives its first frame.
    var usedHandoff = false
    var retryDeadline: ContinuousClock.Instant?

    private var firstFrameTimeout: Task<Void, Never>?

    init(updates: (@Sendable () -> AsyncStream<HostNetworkPath>)?) {
      self.updates = updates
    }

    mutating func beginHandshake(on transport: any HostTransport, timeout: Duration) {
      if latest != .unavailable {
        connectedRoute = latest
      }
      firstFrameTimeout = Task {
        try? await Task.sleep(for: timeout)
        guard !Task.isCancelled else { return }
        await transport.close()
      }
    }

    mutating func cancelHandshakeDeadline() {
      firstFrameTimeout?.cancel()
      firstFrameTimeout = nil
    }

    mutating func receivedFirstFrame() {
      cancelHandshakeDeadline()
      usedHandoff = false
      retryDeadline = nil
    }

    mutating func cancel() {
      cancelHandshakeDeadline()
      monitoring?.cancel()
      debounce?.cancel()
      self = Self(updates: updates)
    }
  }

  /// Reconnects at once, for example when the app returns to the foreground, where the old socket is
  /// usually dead. `forceSnapshot` asks for a full snapshot instead of a replay (pull to refresh).
  public func reconnectNow(forceSnapshot: Bool = false) async {
    guard running else {
      return
    }
    self.forceSnapshot = self.forceSnapshot || forceSnapshot
    attempt = 0
    path.usedHandoff = false
    path.retryDeadline = nil
    await restartConnection()
  }

  /// Ensures connectivity after `.scenePhase == .active`:
  /// - Pure `.inactive -> .active` transitions (`fromBackground == false`) never drop a live socket or an attempt
  ///   that just started: the process was not suspended, so both still work.
  /// - Background returns (`fromBackground == true`) probe a live socket that has active `inFlight` work with
  ///   a ping instead of killing an active upload; dead sockets fail the ping and reconnect immediately.
  public func ensureConnectedAfterForeground(fromBackground: Bool) async {
    guard running else { return }
    if !fromBackground {
      if isLive {
        return
      }
      await retryNow()
      return
    }
    if isLive, !inFlight.isEmpty, let transport {
      do {
        try await sendPing(transport)
      } catch {
        await reconnectNow()
      }
      return
    }
    await reconnectNow()
  }

  func monitorPath() {
    guard let updates = path.updates else { return }
    let stream = updates()
    path.monitoring = Task {
      for await event in stream {
        guard !Task.isCancelled else { return }
        await self.pathChanged(event)
      }
    }
  }

  private func pathChanged(_ event: HostNetworkPath) async {
    if path.latest != event.route {
      path.debounce?.cancel()
      if path.latest == nil, event.route != .unavailable {
        // The first sample describes the route on which start() already opened the socket.
        path.connectedRoute = event.route
      }
      path.latest = event.route
      if path.connectedRoute != event.route {
        path.debounce = Task {
          try? await Task.sleep(for: .milliseconds(350))
          guard !Task.isCancelled, path.connectedRoute != event.route else { return }
          if event.route != .unavailable {
            if path.usedHandoff {
              guard path.connectedRoute == .unavailable else { return }
              if let deadline = path.retryDeadline {
                // There is a network again: say when the next attempt starts, so Retry is back meanwhile.
                let next = now().addingTimeInterval((deadline - .now) / .seconds(1))
                await store.setAttempt(.waiting(until: next, reason: lastFailure ?? ""))
                try? await Task.sleep(until: deadline, clock: .continuous)
                // A tap on Retry may have connected on this route already.
                guard !Task.isCancelled, path.connectedRoute != event.route else { return }
              }
            }
            path.usedHandoff = true
          }
          await restartConnection()
        }
      }
    }
    await store.setLinkQuality(event.route == .unavailable ? .unknown : event.quality)
  }
}
