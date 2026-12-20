import Foundation
import Hummingbird
import HummingbirdWebSocket
import TamokProtocol

extension HostServer {
  private enum BridgeSide: Sendable {
    case inbound
    case outbound
  }

  /// Builds the host's default port-forward service: strictly limited to ports currently advertised by live sessions
  /// in `SessionResourceSource` and explicitly refusing `HostServer`'s own listening ports.
  func makePortForwardService() -> PortForwardService {
    PortForwardService(
      reservedPorts: { [config, boundPort] in
        var ports = Set<Int>()
        if config.port > 0 {
          ports.insert(config.port)
        }
        if let live = boundPort.value, live > 0 {
          ports.insert(live)
        }
        return ports
      },
      isPortAllowed: { [resources] port, sessionId in
        await resources.isAdvertising(port: port, sessionId: sessionId)
      }
    )
  }

  /// Registers `/v1/tunnels/tcp` for explicit click/tap-to-tunnel loopback TCP forwarding (`TAM-245`).
  /// Enforces `checkClientPeer` + no browser `Origin` + paired-device auth, numeric loopback targets only
  /// (`127.0.0.1` / `::1`) advertised by a live session (excluding host ports), audit logging, per-device
  /// concurrency cap, 64 KiB frame cap, idle timeout, and graceful half-close drain.
  func addPortForwardRoute(to router: Router<TamokRequestContext>, service: PortForwardService) {
    router.ws("/v1/tunnels/tcp") { request, context in
      try checkClientPeer(request, context)
      guard request.headers[HeaderNames.origin] == nil else { throw HTTPError(.forbidden) }
      _ = try await authenticateDevice(request)
      return .upgrade([:])
    } onUpgrade: { inbound, outbound, context in
      guard let device = try? await authenticateDevice(context.request) else {
        try? await outbound.close(.policyViolation, reason: PortForwardCloseReason.unauthorized.rawValue)
        return
      }
      let peer = context.request.headers[HeaderNames.tailscaleLogin] ?? "loopback"
      let socket = await sockets.opened(outbound)
      await handlePortForwardSocket(
        deviceId: device.id, peer: peer, inbound: inbound, outbound: outbound, service: service
      )
      await sockets.closed(socket)
    }
  }

  private func handlePortForwardSocket(
    deviceId: String,
    peer: String,
    inbound: WebSocketInboundStream,
    outbound: WebSocketOutboundWriter,
    service: PortForwardService
  ) async {
    var messages = inbound.messages(maxSize: PortForwardLimits.maxFrameBytes).makeAsyncIterator()
    let handshakeWatchdog = Task {
      try? await Task.sleep(for: .seconds(5))
      guard !Task.isCancelled else { return }
      try? await outbound.close(.goingAway, reason: PortForwardCloseReason.idleTimeout.rawValue)
    }
    let request = await readHandshake(from: &messages)
    handshakeWatchdog.cancel()

    guard let request else {
      await rejectHandshake(deviceId: deviceId, peer: peer, outbound: outbound)
      return
    }
    guard let tunnel = await openAuditedTunnel(
      request: request, deviceId: deviceId, peer: peer, outbound: outbound, service: service
    ) else { return }

    await sendReply(
      PortForwardReply(ok: true, targetHost: tunnel.target.host, targetPort: tunnel.target.port),
      to: outbound
    )
    await bridgeTunnel(
      stream: tunnel.stream, deviceId: deviceId, messages: messages, outbound: outbound, service: service
    )
    await tunnel.stream.close()
    await service.release(id: tunnel.id, deviceId: deviceId)
  }

  private func rejectHandshake(deviceId: String, peer: String, outbound: WebSocketOutboundWriter) async {
    await recordPortForwardAudit(
      deviceId: deviceId, sessionId: "", result: PortForwardCloseReason.invalidTarget.rawValue,
      detail: "invalid-handshake peer=\(peer)"
    )
    await sendReply(PortForwardReply(ok: false, error: PortForwardError.invalidTarget.message), to: outbound)
    try? await outbound.close(.policyViolation, reason: PortForwardCloseReason.invalidTarget.rawValue)
  }

  private func openAuditedTunnel(
    request: PortForwardRequest,
    deviceId: String,
    peer: String,
    outbound: WebSocketOutboundWriter,
    service: PortForwardService
  ) async -> PortForwardService.OpenedTunnel? {
    let detail = Self.portForwardDetail(host: request.host, port: request.port, peer: peer)
    let auditSession = String((request.sessionId ?? "").prefix(PortForwardLimits.maxSessionIDCharacters))
    guard await recordPortForwardIntent(deviceId: deviceId, sessionId: auditSession, detail: detail) else {
      await sendReply(PortForwardReply(ok: false, error: AuditLog.unavailable.message), to: outbound)
      try? await outbound.close(.goingAway, reason: PortForwardCloseReason.connectFailed.rawValue)
      return nil
    }
    do {
      let tunnel = try await service.open(request: request, deviceId: deviceId)
      await recordPortForwardAudit(
        deviceId: deviceId, sessionId: tunnel.target.sessionId ?? "", result: "ok",
        detail: Self.portForwardDetail(host: tunnel.target.host, port: tunnel.target.port, peer: peer)
      )
      return tunnel
    } catch {
      await recordPortForwardAudit(
        deviceId: deviceId, sessionId: auditSession, result: error.closeReason.rawValue, detail: detail
      )
      await sendReply(PortForwardReply(ok: false, error: error.message), to: outbound)
      let isPolicy = error == .invalidTarget || error == .portNotAllowed || error == .tunnelLimitReached
      try? await outbound.close(isPolicy ? .policyViolation : .goingAway, reason: error.closeReason.rawValue)
      return nil
    }
  }

  private func recordPortForwardIntent(deviceId: String, sessionId: String, detail: String) async -> Bool {
    let entry = AuditEntry(
      time: Date(), deviceId: deviceId, sessionId: sessionId, kind: .portForward,
      byteCount: 0, result: AuditEntry.requested, detail: detail
    )
    do {
      try await audit.recordIntent(entry)
      return true
    } catch {
      return false
    }
  }

  private func recordPortForwardAudit(deviceId: String, sessionId: String, result: String, detail: String) async {
    await audit.recordOutcome(AuditEntry(
      time: Date(), deviceId: deviceId, sessionId: sessionId, kind: .portForward,
      byteCount: 0, result: result, detail: detail
    ))
  }

  private static func portForwardDetail(host: String, port: Int, peer: String) -> String {
    let cleanHost = String(host.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
    let cleanPeer = String(peer.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
    return "\(cleanHost):\(port) peer=\(cleanPeer)"
  }

  private struct TunnelBridge: Sendable {
    var stream: any LoopbackTCPStream
    var deviceId: String
    var outbound: WebSocketOutboundWriter
    var activity: SharedValue<ContinuousClock.Instant>
  }

  private func bridgeTunnel(
    stream: any LoopbackTCPStream,
    deviceId: String,
    messages: sending WebSocketInboundMessageStream.AsyncIterator,
    outbound: WebSocketOutboundWriter,
    service: PortForwardService
  ) async {
    let idleTimeout = service.idleTimeout
    let halfCloseDrainTimeout = service.halfCloseDrainTimeout
    let bridge = TunnelBridge(
      stream: stream, deviceId: deviceId, outbound: outbound, activity: SharedValue(ContinuousClock.now)
    )
    let idleTask = startIdleWatchdog(bridge: bridge, timeout: idleTimeout)
    defer { idleTask.cancel() }

    let (sides, signalSide) = AsyncStream.makeStream(of: BridgeSide.self)
    let outboundTask = Task {
      await forwardOutbound(bridge: bridge)
      signalSide.yield(.outbound)
    }
    let inboundTask = startInboundTask(messages: messages, bridge: bridge, signal: signalSide)

    var sideIterator = sides.makeAsyncIterator()
    switch await sideIterator.next() {
    case .outbound:
      inboundTask.cancel()
      await stream.close()
    case .inbound:
      // Client closed WS send side: inbound sent TCP FIN via `closeWrite()` so trailing response bytes drain.
      let drainLimit = min(idleTimeout, halfCloseDrainTimeout)
      let drainWatchdog = Task {
        try? await Task.sleep(for: drainLimit)
        guard !Task.isCancelled else { return }
        await stream.close()
        try? await outbound.close(.normalClosure, reason: PortForwardCloseReason.peerClosed.rawValue)
      }
      await outboundTask.value
      drainWatchdog.cancel()
    case nil:
      inboundTask.cancel()
      outboundTask.cancel()
    }
    signalSide.finish()
  }

  private func startIdleWatchdog(bridge: TunnelBridge, timeout: Duration) -> Task<Void, Never> {
    Task {
      while !Task.isCancelled {
        let deadline = bridge.activity.value + timeout
        do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
        if ContinuousClock.now - bridge.activity.value >= timeout {
          await bridge.stream.close()
          try? await bridge.outbound.close(.goingAway, reason: PortForwardCloseReason.idleTimeout.rawValue)
          return
        }
      }
    }
  }

  private func startInboundTask(
    messages: sending WebSocketInboundMessageStream.AsyncIterator,
    bridge: TunnelBridge,
    signal: AsyncStream<BridgeSide>.Continuation
  ) -> Task<Void, Never> {
    let devices = devices
    return Task {
      var iterator = messages
      while !Task.isCancelled {
        do {
          guard let frame = try await iterator.next() else { break }
          guard await devices.contains(id: bridge.deviceId) else {
            await bridge.stream.close()
            try? await bridge.outbound.close(.policyViolation, reason: PortForwardCloseReason.unauthorized.rawValue)
            signal.yield(.inbound)
            return
          }
          if case let .binary(buffer) = frame {
            let bytes = Data(buffer.readableBytesView)
            if !bytes.isEmpty {
              bridge.activity.set(.now)
              try await bridge.stream.write(bytes)
            }
          }
        } catch {
          break
        }
      }
      await bridge.stream.closeWrite()
      signal.yield(.inbound)
    }
  }

  private func forwardOutbound(bridge: TunnelBridge) async {
    while !Task.isCancelled {
      do {
        let chunk = try await bridge.stream.read(maxLength: PortForwardLimits.maxFrameBytes)
        guard !chunk.isEmpty else { break }
        bridge.activity.set(.now)
        try await bridge.outbound.writeBinaryMessage(ByteBuffer(bytes: chunk))
      } catch {
        break
      }
    }
    try? await bridge.outbound.close(.normalClosure, reason: PortForwardCloseReason.peerClosed.rawValue)
  }

  private func readHandshake(
    from messages: inout WebSocketInboundMessageStream.AsyncIterator
  ) async -> PortForwardRequest? {
    do {
      guard let message = try await messages.next() else { return nil }
      let data = switch message {
      case let .text(text):
        Data(text.utf8)
      case let .binary(buffer):
        Data(buffer.readableBytesView)
      }
      guard data.count <= PortForwardLimits.maxHandshakeBytes else { return nil }
      return try WireCoding.decoder().decode(PortForwardRequest.self, from: data)
    } catch {
      return nil
    }
  }

  private func sendReply(_ reply: PortForwardReply, to outbound: WebSocketOutboundWriter) async {
    guard let data = try? WireCoding.wireEncoder().encode(reply),
          let text = String(bytes: data, encoding: .utf8)
    else { return }
    try? await outbound.write(.text(text))
  }
}
