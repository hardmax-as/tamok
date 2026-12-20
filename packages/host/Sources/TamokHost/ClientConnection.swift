import Foundation
import HummingbirdWebSocket
import TamokProtocol

/// One WebSocket client, after HTTP auth. Speaks protocol v1:
/// `hello` first, then snapshot or replayed deltas, then live deltas; per-session `subscribe` streams of
/// transcript and screen; writes with exactly one `writeResult` each, rate-limited and audited.
///
/// The connection dispatches frames in order. A single writer drains the bounded outbox.
final class ClientConnection {
  static let helloTimeout: Duration = .seconds(10)
  static let maxSubscriptions = 16
  static let transcriptLimit = 200
  /// The longest one send may wait for the transport before the connection is closed.
  static let sendStallLimit: Duration = .seconds(30)

  let server: HostServer
  let deviceId: String
  /// Identifies this connection in `SessionPresence`.
  let id = UUID()
  let outbox: Outbox
  let inventoryRequests = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingOldest(1))
  var searchTask: Task<Void, Never>?
  var searchV1 = false
  var searchLimiter = RateLimiter(limit: 6, window: .seconds(10))
  var groupsEnabled = false
  var sizeEnabled = false
  var lastSizeClaim: UInt64 = 0
  var conversationLimiter = RateLimiter(limit: 12, window: .seconds(10))
  var approvalRead: ApprovalRead?
  var historyLimiter = RateLimiter(limit: 3, window: .seconds(10))
  var sizeLimiter = RateLimiter()
  var sizeReceipts = SizeReceipts()
  var grants: [String: PaneGrant] = [:]
  private(set) var subscriptions: [String: Task<Void, Never>] = [:]
  private(set) var screenSubscriptions: Set<String> = []

  private static func spawnHelloWatchdog(
    clock: any Clock<Duration>, outbound: WebSocketOutboundWriter
  ) -> Task<Void, Never> {
    Task {
      try? await clock.sleep(for: Self.helloTimeout)
      guard !Task.isCancelled else { return }
      try? await outbound.close(.policyViolation, reason: "hello timeout")
    }
  }

  private static func spawnWriter(
    outbox: Outbox, devices: DeviceStore, deviceId: String, clock: any Clock<Duration>,
    outbound: WebSocketOutboundWriter
  ) -> Task<Void, Never> {
    Task {
      await Self.writeFrames(outbox, devices: devices, deviceId: deviceId, clock: clock) { text in
        try await outbound.writeTextMessage(text)
      }
    }
  }

  init(server: HostServer, deviceId: String, outbox: Outbox = Outbox()) {
    self.server = server
    self.deviceId = deviceId
    self.outbox = outbox
  }

  func run(inbound: WebSocketInboundStream, outbound: WebSocketOutboundWriter) async {
    var messages = inbound.messages(maxSize: WireLimits.maxFrameBytes).makeAsyncIterator()
    let watchdog = Self.spawnHelloWatchdog(clock: server.clock, outbound: outbound)

    guard let hello = await readHello(&messages, outbound: outbound), await server.devices.contains(id: deviceId) else {
      watchdog.cancel()
      return
    }
    watchdog.cancel()

    // 2. writer, initial frames, live deltas
    let writer = Self.spawnWriter(
      outbox: outbox, devices: server.devices, deviceId: deviceId, clock: server.clock, outbound: outbound
    )
    if let window = hello.terminalWindow, server.config.terminalDevices.contains(deviceId) {
      await server.terminalOwners.open(device: deviceId, connection: id, window: window)
    }
    // Relay mode (TAM-147): the route comes before any session frame, so the phone registers with the relay and
    // never sends this host its APNs token. In direct mode nothing is sent and the phone sends its token as before.
    if let route = await pushRoute() {
      outbox.yield(.pushRoute(route))
    }
    let subscription = await server.registry.connect(lastSeq: hello.lastSeq)
    for frame in subscription.initial {
      outbox.yield(frame)
    }
    sizeEnabled = hello.wantsSizeControl == true && server.config.keeper?.sizeDevices.contains(deviceId) == true
    let stopSideStreams = await forwardAllSideStreams(hello)
    let forwarder = Task { [outbox] in
      for await frame in subscription.stream {
        outbox.yield(frame)
      }
    }
    if hello.wantsAgentMarks == true, let source = server.agentMarks {
      await outbox.yield(.agentMarks(source.read()))
    }

    // 3. inbound loop
    await pump(&messages)

    // 4. cleanup
    await server.terminalOwners.close(connection: id)
    grants.removeAll()
    subscriptions.values.forEach { $0.cancel() }
    subscriptions.removeAll()
    screenSubscriptions.removeAll()
    forwarder.cancel()
    await server.presence.remove(connection: id)
    await stopSideStreams()
    await server.registry.disconnect(subscription.id)
    outbox.finish()
    writer.cancel()
  }

  private func pump(_ messages: inout WebSocketInboundMessageStream.AsyncIterator) async {
    defer { searchTask?.cancel() }
    do {
      while let message = try await messages.next() {
        guard !Task.isCancelled, await server.devices.contains(id: deviceId) else { return }
        guard case let .text(text) = message,
              let frame = try? WireCoding.decoder().decode(ClientFrame.self, from: Data(text.utf8))
        else {
          answerUndecodable(message)
          continue
        }
        await handle(frame)
      }
    } catch {
      if !Task.isCancelled, !(error is CancellationError) {
        let nsError = error as NSError
        let reason = "ws inbound error: \(type(of: error)) (\(nsError.domain) \(nsError.code))\n"
        FileHandle.standardError.write(Data(reason.utf8))
      }
    }
  }

  /// Reads the first frame. Anything but a valid v1 `hello` from the authenticated device ends the
  /// connection with an error frame.
  private func readHello(
    _ messages: inout WebSocketInboundMessageStream.AsyncIterator,
    outbound: WebSocketOutboundWriter
  ) async -> Hello? {
    let first: WebSocketMessage?
    do { first = try await messages.next() } catch { return nil }
    guard case let .text(text) = first,
          case let .hello(hello) = try? WireCoding.decoder().decode(ClientFrame.self, from: Data(text.utf8))
    else {
      await reject(outbound, WireError(code: .unauthorized, message: "The first frame must be hello"))
      return nil
    }
    guard hello.protocolVersion == ProtocolVersion.current else {
      await reject(
        outbound,
        WireError(
          code: .unsupportedVersion,
          message: "This host speaks protocol v\(ProtocolVersion.current)"
        )
      )
      return nil
    }
    guard hello.deviceId == deviceId else {
      await reject(outbound, WireError(code: .unauthorized, message: "Device id does not match the token"))
      return nil
    }
    searchV1 = hello.agentSearchVersion == 1
    return hello
  }

  private func reject(_ outbound: WebSocketOutboundWriter, _ error: WireError) async {
    if let text = Self.encode(.error(error)) {
      try? await outbound.writeTextMessage(text)
    }
    try? await outbound.close(.policyViolation, reason: nil)
  }

  // MARK: Frames

  // One case per group of client frames; the groups' handlers do the work.
  // swiftlint:disable:next cyclomatic_complexity
  private func handle(_ frame: ClientFrame) async {
    switch frame {
    case .hello:
      outbox.yield(.error(WireError(code: .notSupported, message: "hello was already received")))
    case .searchAgentSessions, .deleteAgentSearchIndex, .subscribe, .unsubscribe, .sizeControl, .readTerminalHistory,
         .readApprovalPage,
         .readCodexConversation:
      await handleReaderRequest(frame)
    case let .sendText(requestId, sessionId, text):
      await write(requestId: requestId, sessionId: sessionId, kind: .sendText, byteCount: text.utf8.count) {
        try Self.checkComposer(text)
        try await self.server.registry.send(text: text, sessionID: sessionId, forReceipt: true)
      }
    case let .sendKey(requestId, sessionId, key, terminalInstance):
      await write(requestId: requestId, sessionId: sessionId, kind: .sendKey, byteCount: 0) {
        try await self.checkKeyboardGrant(sessionId)
        try await self.server.registry.send(key: key, sessionID: sessionId, instance: terminalInstance)
      }
    case let .readSendReceipt(requestId, originalId):
      await readSendReceipt(requestId: requestId, originalId: originalId)
    case let .sheetInput(requestId, sessionId, revision, input):
      await handleSheetInput(input, requestId: requestId, sessionId: sessionId, revision: revision)
    case .sendToPrompt, .broadcastText, .interruptAndSend, .sendQueuedNow, .deliverReviewedQueue, .paste,
         .readSubagent, .uploadAttachment, .saveRepositoryAttachment, .readFile, .setModel, .liveDraft,
         .submitLiveDraft:
      await handleSessionView(frame)
    case .readPullRequest, .readChanges, .readDiff, .readBranchDiff, .commit, .commitFiles, .push, .readStartOptions,
         .resumeKeeper, .startManagedShell, .startSession, .startConfiguredSession, .startPermissionSession,
         .resumeSession, .cancelResumeClaim:
      await handleChangesOrStart(frame)
    case let .answerPermission(requestId, sessionId, permissionId, decision):
      let bytes = Self.byteCount(of: decision)
      await write(requestId: requestId, sessionId: sessionId, kind: .answerPermission, byteCount: bytes) {
        try await self.answer(sessionId: sessionId, permissionId: permissionId, decision: decision)
      }
    case .liveActivityToken, .registerPushToken, .registerPushRelay, .viewing, .requestTestPush, .readRepoLogo,
         .readWorktreeCleanup, .removeWorktree, .readSettings, .readLocalModels, .updateSettings, .planHooks,
         .applyHooks, .restartHost, .revokeDevice, .readNjunisInstallStatus, .installNjunis, .listGroups, .createGroup,
         .renameGroup, .setGroupTint, .deleteGroup, .reorderGroups, .reorderGroupsIfCurrent, .moveGroupMember:
      await handleDeviceRequest(frame)
    case let .readTranscriptPage(requestId, sessionId, before):
      readTranscriptPage(requestId: requestId, sessionId: sessionId, before: before)
    case .parkSession, .unparkSession, .archiveSession, .renameSession, .closeSession:
      await handleParking(frame)
    case let .ping(nonce):
      if !grants.isEmpty, await !(server.devices.contains(id: deviceId)) {
        grants.removeAll()
      }
      outbox.yield(.pong(nonce: nonce))
    }
  }
}

extension ClientConnection {
  private func handleReaderRequest(_ frame: ClientFrame) async {
    switch frame {
    case .searchAgentSessions, .deleteAgentSearchIndex:
      await handleAgentSearch(frame)
    case let .readCodexConversation(requestId, read):
      await readCodexConversation(requestId: requestId, read: read)
    case let .readApprovalPage(id, session, permission, digest, offset):
      await readApprovalPage(id: id, session: session, permission: permission, digest: digest, offset: offset)
    case let .readTerminalHistory(requestId, sessionId, before):
      await readTerminalHistory(requestId: requestId, sessionId: sessionId, before: before)
    case let .subscribe(sessionId, transcript, screen):
      await subscribe(sessionId: sessionId, transcript: transcript, screen: screen)
    case let .sizeControl(requestId, sessionId, owner, action):
      await sizeRequest(action, owner: owner, session: sessionId, request: requestId)
    case let .unsubscribe(sessionId):
      await server.terminalOwners.observe(connection: id, session: sessionId, enabled: false)
      grants.removeValue(forKey: sessionId)
      subscriptions.removeValue(forKey: sessionId)?.cancel()
      screenSubscriptions.remove(sessionId)
    default: break
    }
  }

  private func subscribe(sessionId: String, transcript: Bool, screen: Bool) async {
    await server.terminalOwners.observe(connection: id, session: sessionId, enabled: false)
    subscriptions.removeValue(forKey: sessionId)?.cancel()
    screenSubscriptions.remove(sessionId)
    defer {
      if subscriptions[sessionId] == nil {
        grants.removeValue(forKey: sessionId)
      }
    }
    guard await server.registry.session(sessionId) != nil else {
      outbox.yield(.error(WireError(code: .unknownSession, message: "No session \(sessionId.prefix(100))")))
      return
    }
    guard subscriptions.count < Self.maxSubscriptions else {
      outbox.yield(.error(WireError(code: .notSupported, message: "Too many subscriptions")))
      return
    }
    guard transcript || screen else { return }
    if screen {
      screenSubscriptions.insert(sessionId)
    }
    await server.terminalOwners.observe(connection: id, session: sessionId, enabled: screen)
    let registry = server.registry
    let outbox = outbox
    let attachments = server.attachments
    let transcriptInterval = server.config.transcriptInterval
    let screenInterval = server.config.screenInterval
    subscriptions[sessionId] = Task {
      await withTaskGroup(of: Void.self) { group in
        if transcript {
          group.addTask {
            await SubscriptionStreams.transcript(
              sessionId,
              registry: registry,
              outbox: outbox,
              interval: transcriptInterval, attachments: attachments
            )
          }
          // The reply while it streams belongs with the chat (TAM-44).
          group.addTask {
            await SubscriptionStreams.streamingText(
              sessionId, registry: registry, outbox: outbox, interval: screenInterval
            )
          }
        }
        if screen {
          group.addTask {
            await SubscriptionStreams.screen(sessionId, registry: registry, outbox: outbox, interval: screenInterval)
          }
        }
      }
    }
  }
}

extension ClientConnection {
  static func byteCount(of decision: PermissionDecision) -> Int {
    switch decision {
    case .allow: 0
    case let .deny(message): message?.utf8.count ?? 0
    case let .answer(text), let .customAnswer(text): text.utf8.count
    }
  }

  static func encode(_ frame: ServerFrame) -> String? {
    guard let data = try? WireCoding.wireEncoder().encode(frame.withCompactPullRequests) else { return nil }
    return String(bytes: data, encoding: .utf8)
  }

  static func wireError(_ error: any Error) -> WireError {
    switch error {
    case let error as WireError:
      error
    case SourceError.notSupported:
      WireError(code: .notSupported, message: "This session does not support that")
    case let SourceError.readOnly(reason):
      WireError(code: .notSupported, message: reason)
    case SourceError.unknownSession:
      WireError(code: .unknownSession, message: "No such session")
    case SourceError.stalePrompt:
      WireError(code: .stalePrompt, message: "That prompt is no longer open")
    default:
      // Adapter details (stderr, paths) stay on the host.
      WireError(code: .adapterFailed, message: "The session source failed")
    }
  }
}
