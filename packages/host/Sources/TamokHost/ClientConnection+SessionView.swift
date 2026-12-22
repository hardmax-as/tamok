import Foundation
import HummingbirdWebSocket
import TamokProtocol

/// Interrupt and send (TAM-17), for `ClientFrame.interruptAndSend`: the stop button on the phone.
extension ClientConnection {
  static let unknownWrite = WireError(
    code: .notSupported,
    message: "This host does not know that command. Update tamok-host on the Mac."
  )

  /// `ClientFrame.interruptAndSend` and `.paste`: one write each, rate-limited, audited, one `writeResult`.
  /// `.readSubagent` is a read (ClientConnection+Subagents.swift).
  func handleSessionView(_ frame: ClientFrame) async {
    switch frame {
    case let .sendToPrompt(requestId, sessionId, revision, text):
      await sendToPrompt(requestId: requestId, sessionId: sessionId, revision: revision, text: text)
    case let .broadcastText(requestId, sessionId, revision, text):
      await broadcast(requestId: requestId, sessionId: sessionId, revision: revision, text: text)
    case let .setModel(requestId, sessionId, change):
      await setModel(requestId: requestId, sessionId: sessionId, change: change)
    case let .interruptAndSend(requestId, sessionId, text, terminalInstance, recipient):
      await write(requestId: requestId, sessionId: sessionId, kind: .sendText, byteCount: text.utf8.count) {
        try Self.checkComposer(text)
        try await self.checkKeyboardGrant(sessionId)
        try await self.server.registry.whileOpen(recipient, in: sessionId) {
          try await self.interruptThenSend(text, sessionId: sessionId, instance: terminalInstance)
        }
      }
    case .sendQueuedNow, .deliverReviewedQueue:
      await handleQueue(frame)
    case let .paste(requestId, sessionId, text, terminalInstance):
      await write(requestId: requestId, sessionId: sessionId, kind: .paste, byteCount: text.utf8.count) {
        try Self.checkComposer(text)
        try await self.checkKeyboardGrant(sessionId)
        try await self.server.registry.paste(text: text, sessionID: sessionId, instance: terminalInstance)
      }
    case let .readSubagent(requestId, sessionId, subagentId):
      await readSubagent(requestId: requestId, sessionId: sessionId, subagentId: subagentId)
    case let .liveDraft(requestId, sessionId, draft):
      let check = TerminalInputCheck(registry: server.registry, session: sessionId)
      await TerminalInputCheck.$current.withValue(check) {
        await liveDraftEdit(requestId: requestId, sessionId: sessionId, draft: draft)
      }
    case let .submitLiveDraft(requestId, sessionId, draft, typed, interrupt, recipient):
      await submitLiveDraft(
        requestId: requestId, sessionId: sessionId, draft: draft, typed: typed, interrupt: interrupt,
        recipient: recipient
      )
    default:
      // Attachments and file previews (TAM-25, ClientConnection+Attachments.swift).
      await handleAttachments(frame)
    }
  }

  func sendText(_ text: String, requestId: String, sessionId: String, recipient: TextRecipient?) async {
    await write(requestId: requestId, sessionId: sessionId, kind: .sendText, byteCount: text.utf8.count) {
      try Self.checkComposer(text)
      try await self.server.registry.whileOpen(recipient, in: sessionId) {
        try await self.server.registry.send(text: text, sessionID: sessionId, forReceipt: true)
      }
    }
  }

  func readSendReceipt(requestId: String, originalId: String) async {
    do {
      try await requirePairedDevice()
      let error = await server.gate.receipt(deviceId: deviceId, originalId: originalId)
      outbox.yield(.writeResult(requestId: requestId, error: error))
    } catch {
      // Only the cached original write can confirm that no input reached the session.
      var lookupError = Self.wireError(error)
      lookupError.noSessionInput = nil
      outbox.yield(.writeResult(requestId: requestId, error: lookupError))
    }
  }

  private func broadcast(requestId: String, sessionId: String, revision: UUID, text: String) async {
    await write(
      requestId: requestId,
      sessionId: sessionId,
      kind: .sendText,
      byteCount: text.utf8.count,
      detail: "broadcast"
    ) {
      guard BroadcastMessage.isValid(text) else {
        throw WireError(
          code: .refused,
          message: BroadcastMessage.contentWarning(text) ?? "Invalid broadcast message.",
          noSessionInput: true
        )
      }
      try await self.checkKeyboardGrant(sessionId)
      try await self.server.registry.broadcast(text, sessionID: sessionId, revision: revision)
    }
  }

  private func sendToPrompt(requestId: String, sessionId: String, revision: UUID, text: String) async {
    await write(requestId: requestId, sessionId: sessionId, kind: .sendText, byteCount: text.utf8.count) {
      guard BroadcastMessage.isValid(text) else {
        throw WireError(code: .refused, message: "Review this message in the foreground.", noSessionInput: true)
      }
      do {
        try await self.server.registry.broadcast(text, sessionID: sessionId, revision: revision)
      } catch let error as WireError where error == BroadcastOffer.changed {
        throw WireError(code: .stalePrompt, message: "Needs attention: the prompt changed.", noSessionInput: true)
      }
    }
  }

  /// A frame this host cannot decode. A write from a newer app (it carries a `requestId`) is answered with
  /// `notSupported`, so the app does not wait for a timeout; anything else gets an error frame.
  func answerUndecodable(_ message: WebSocketMessage?) {
    Self.answerUndecodable(message, outbox: outbox)
  }

  static func answerUndecodable(_ message: WebSocketMessage?, outbox: Outbox) {
    if case let .text(text) = message, let requestId = ClientFrame.requestId(inUndecodable: Data(text.utf8)) {
      outbox.yield(.writeResult(requestId: requestId, error: unknownWrite))
    } else {
      outbox.yield(.error(WireError(code: .notSupported, message: "Malformed frame")))
    }
  }

  /// How often the session's state is checked while waiting for the agent to stop, and how many checks
  /// pass between re-reads of its source (sources without change signals update only when re-read).
  static let interruptPoll: Duration = .milliseconds(100)
  static let interruptRefreshEvery = 5

  /// Presses Esc when the session is working, waits until it is not (at most `HostConfig.interruptWait`),
  /// then pastes `text` and presses Enter. An agent that already stopped gets no Esc: a second Esc in
  /// Claude Code opens its rewind menu, which would swallow the text.
  ///
  /// The Esc is audited here as `.interrupt`; the caller (`write`) audits the text as `.sendText`.
  func interruptThenSend(_ text: String, sessionId: String, instance: UUID? = nil) async throws {
    try await afterInterruptIfWorking(true, sessionId: sessionId, instance: instance) {
      try await self.requirePairedDevice()
      try await self.server.registry.send(text: text, sessionID: sessionId, instance: instance)
    }
  }

  /// A later refusal describes only its own step. Once Escape succeeds, the receipt for the whole request
  /// must account for that key, even if waiting, reauthorization or the following write fails.
  func afterInterruptIfWorking(
    _ interrupt: Bool, sessionId: String, instance: UUID? = nil, perform: () async throws -> Void
  ) async throws {
    let registry = server.registry
    guard interrupt, await registry.session(sessionId)?.state == .working else { return try await perform() }
    do {
      try await registry.send(key: .escape, sessionID: sessionId, instance: instance)
      await auditInterrupt(sessionId: sessionId, result: nil)
    } catch {
      await auditInterrupt(sessionId: sessionId, result: Self.wireError(error))
      throw error
    }
    do {
      try await Self.waitUntilStopped(sessionId, registry: registry, limit: server.config.interruptWait)
      try await perform()
    } catch {
      throw DeliveredInput.escape.followedByFailure(error)
    }
  }

  /// Returns once the session is anything but `.working` (or gone), or when `limit` has passed.
  static func waitUntilStopped(_ sessionId: String, registry: SessionRegistry, limit: Duration) async throws {
    let deadline = ContinuousClock.now + limit
    var checks = 0
    while await registry.session(sessionId)?.state == .working {
      guard ContinuousClock.now < deadline else { return }
      try await Task.sleep(for: min(interruptPoll, deadline - ContinuousClock.now))
      checks += 1
      if checks.isMultiple(of: interruptRefreshEvery) {
        await registry.refreshSource(of: sessionId)
      }
    }
  }

  func auditInterrupt(sessionId: String, result: WireError?) async {
    let entry = AuditEntry(
      time: Date(),
      deviceId: deviceId,
      sessionId: String(sessionId.prefix(256)),
      kind: .interrupt,
      byteCount: 0,
      result: result?.code.rawValue ?? "ok"
    )
    await server.audit.recordOutcome(entry)
  }
}
