import Foundation
import Hummingbird
import HummingbirdWebSocket
import TamokProtocol

extension HostServer {
  func addTerminalRoute(to router: Router<TamokRequestContext>) {
    router.ws("/v1/terminal") { request, context in
      try checkClientPeer(request, context)
      let device = try await authenticateDevice(request)
      guard config.terminalDevices.contains(device.id) else { throw HTTPError(.forbidden) }
      return .upgrade([:])
    } onUpgrade: { inbound, outbound, context in
      guard let device = try? await authenticateDevice(context.request) else { return }
      let socket = await sockets.opened(outbound)
      var messages = inbound.messages(maxSize: 12 * 1024).makeAsyncIterator()
      let activity = SharedValue(ContinuousClock.now)
      let watchdog = Self.watch(activity, outbound: outbound)
      defer { watchdog.cancel() }
      var grant: UUID?
      do {
        let selection = try await Self.terminalMessage(TerminalSelection.self, from: &messages)
        guard selection.session.utf8.count <= 256 else { throw SourceError.notSupported }
        let lease = try await terminalOwners.take(selection, device: device.id)
        grant = lease
        let route = try await registry.route(for: selection.session, needs: .readScreen)
        guard let source = route.source as? any InteractiveSource else { throw SourceError.notSupported }
        let terminal = try await source.attach(route.rawID, instance: selection.instance)
        let turns = TerminalTurns(
          selection: selection, lease: lease, device: device.id, source: source, rawID: route.rawID, terminal: terminal
        )
        if selection.push == true {
          try await pushTerminal(turns, messages: messages, activity: activity, outbound: outbound)
        } else {
          try await answerTerminal(turns, messages: &messages, activity: activity, outbound: outbound)
        }
      } catch {
        // Never include decoding errors, VT, typed bytes or pairing material in a close reason.
        try? await outbound.close(.policyViolation, reason: Self.closeReason(error).rawValue)
      }
      if let grant {
        await terminalOwners.release(grant)
      }
      await sockets.closed(socket)
    }
    addPortForwardRoute(to: router, service: portForward ?? makePortForwardService())
  }

  /// What every turn on one terminal socket is checked against.
  struct TerminalTurns: Sendable {
    let selection: TerminalSelection
    let lease: UUID
    let device: String
    let source: any InteractiveSource
    let rawID: String
    let terminal: any InteractiveTerminal
  }

  private func checkTurn(_ turns: TerminalTurns, input: Data) async throws {
    try await validateTurn(
      turns.selection, device: turns.device, input: input, source: turns.source, rawID: turns.rawID
    )
    try await terminalTurn(
      turns.lease, input: input, device: turns.device, session: turns.selection.session, terminal: turns.terminal
    )
  }

  /// One update per turn, at once: the original exchange for clients that do not ask for push.
  private func answerTerminal(
    _ turns: TerminalTurns,
    messages: inout WebSocketInboundMessageStream.AsyncIterator,
    activity: SharedValue<ContinuousClock.Instant>,
    outbound: WebSocketOutboundWriter
  ) async throws {
    var previous: TerminalGrid?
    var input = Data()
    while !Task.isCancelled {
      try await checkTurn(turns, input: input)
      let grid = try await turns.terminal.screen()
      guard grid.isSupported else { throw SourceError.notSupported }
      let reply = TerminalUpdate(ticket: UUID(), grid: grid == previous ? nil : grid)
      previous = grid
      try await sendTerminalUpdate(reply, device: turns.device, outbound: outbound)
      let turn = try await Self.terminalMessage(TerminalTurn.self, from: &messages)
      guard turn.ticket == reply.ticket else { throw SourceError.stalePrompt }
      activity.set(.now)
      input = turn.input
    }
  }

  /// Updates as the screen changes (TAM-163). A reader keeps the next turn ready, so a parked turn can race it.
  private func pushTerminal(
    _ turns: TerminalTurns,
    messages: sending WebSocketInboundMessageStream.AsyncIterator,
    activity: SharedValue<ContinuousClock.Instant>,
    outbound: WebSocketOutboundWriter
  ) async throws {
    let inbox = TerminalInbox()
    let reader = Task {
      var messages = messages
      do {
        while true {
          let turn = try await Self.terminalMessage(TerminalTurn.self, from: &messages)
          activity.set(.now)
          await inbox.deliver(turn)
        }
      } catch {
        await inbox.fail(error)
      }
    }
    defer { reader.cancel() }
    let push = TerminalPush(
      terminal: turns.terminal,
      inbox: inbox,
      check: { turn in try await checkTurn(turns, input: turn.input) },
      send: { update in try await sendTerminalUpdate(update, device: turns.device, outbound: outbound) }
    )
    try await push.run()
  }

  private func sendTerminalUpdate(
    _ reply: TerminalUpdate, device: String, outbound: WebSocketOutboundWriter
  ) async throws {
    let bytes = try WireCoding.wireEncoder().encode(reply)
    guard await devices.contains(id: device) else { throw SourceError.stalePrompt }
    try await outbound.writeBinaryMessage(ByteBuffer(bytes: bytes))
  }

  /// Every turn re-checks the device and terminal instance. Reading the screen only needs `.readScreen`
  /// (a granted keeper shell has no `.sendKeys`; its keyboard turn is checked by the grant). Typed bytes
  /// into a zmx terminal also need `.sendKeys` and a writable record, so a terminal whose Codex
  /// conversation became ambiguous stays readable but refuses input.
  private func validateTurn(
    _ selection: TerminalSelection, device: String, input: Data, source: any InteractiveSource, rawID: String
  ) async throws {
    guard await devices.contains(id: device),
          let session = await registry.session(selection.session), session.terminalInstance == selection.instance
    else { throw SourceError.stalePrompt }
    if !input.isEmpty, let zmx = source as? ZmxSource {
      guard session.capabilities.contains(.sendKeys) else { throw SourceError.stalePrompt }
      _ = try await zmx.writableRecord(for: rawID)
    }
  }

  private static func closeReason(_ error: any Error) -> TerminalCloseReason {
    switch error {
    case SourceError.readOnly: .busy
    case SourceError.stalePrompt, SourceError.unknownSession: .expired
    case let error as WireError where error.code == .rateLimited: .rateLimited
    default: .unsupported
    }
  }

  private static func watch(_ activity: SharedValue<ContinuousClock.Instant>, outbound: WebSocketOutboundWriter)
    -> Task<Void, Never>
  {
    Task {
      while !Task.isCancelled {
        let deadline = activity.value + .seconds(5)
        do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
        if ContinuousClock.now - activity.value >= .seconds(5) {
          try? await outbound.close(.goingAway, reason: TerminalCloseReason.timeout.rawValue)
          return
        }
      }
    }
  }

  func terminalTurn(
    _ lease: UUID,
    input: Data,
    device: String,
    session: String,
    terminal: any InteractiveTerminal
  ) async throws {
    func entry(_ result: String) -> AuditEntry {
      AuditEntry(
        time: .now, deviceId: device, sessionId: session, kind: .terminalInput, byteCount: input.count, result: result
      )
    }
    if !input.isEmpty {
      // No input reaches the terminal unless its intent is on disk.
      try await audit.recordIntent(entry(AuditEntry.requested))
    }
    let result: Result<Void, any Error>
    do {
      let check = TerminalInputCheck(registry: registry, session: session)
      if !input.isEmpty {
        try await check.check(adapterReadsScreen: false, terminal: terminal)
      }
      try await TerminalInputCheck.$current.withValue(check) {
        try await terminalOwners.turn(lease, bytes: input, terminal: terminal)
      }
      result = .success(())
    } catch {
      result = .failure(error)
    }
    if !input.isEmpty {
      let outcome: String = switch result {
      case .success: "ok"
      case let .failure(error): ClientConnection.wireError(error).code.rawValue
      }
      await audit.recordOutcome(entry(outcome))
    }
    try result.get()
  }

  private static func terminalMessage<T: Decodable>(
    _: T.Type, from messages: inout WebSocketInboundMessageStream.AsyncIterator
  ) async throws -> T {
    guard case let .binary(buffer) = try await messages.next() else { throw SourceError.stalePrompt }
    return try JSONDecoder().decode(T.self, from: Data(buffer.readableBytesView))
  }
}
