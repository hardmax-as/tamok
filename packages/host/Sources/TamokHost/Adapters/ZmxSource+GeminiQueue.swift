import Foundation
import TamokProtocol

/// Screen-verified queued-message support and confirmed `Send now` (`Alt+M`) for `agy` sessions in zmx (`TAM-274`).
extension ZmxSource: ReviewedQueueSource {
  /// Updates `record`'s queued entries and `QueueReview` from the plain visible screen captured during discovery.
  func applyGeminiQueue(
    to record: inout Record,
    previous: Record?,
    screen: String?,
    hasPrompt: Bool,
    now: Date
  ) {
    guard record.match.agent == .gemini, !hasPrompt, record.writable, record.allowsInput, let screen else {
      record.clearQueue()
      return
    }
    let messages = GeminiQueue.parse(screen)
    guard !messages.isEmpty else {
      record.clearQueue()
      return
    }
    let sameConversation = previous?.entry.pid == record.entry.pid
      && previous?.entry.created == record.entry.created
      && previous?.enrichment?.agentSessionID == record.enrichment?.agentSessionID
    let turn = sameConversation ? (previous?.queueTurn ?? UUID()) : UUID()
    let firstSeen = sameConversation ? (previous?.queueFirstSeen ?? now) : now
    let entries = GeminiQueue.entries(from: messages, timestamp: firstSeen)
    guard let review = QueueReview(turn: turn, entries: entries) else {
      record.clearQueue()
      return
    }
    record.queueTurn = turn
    record.queueFirstSeen = firstSeen
    record.queueEntries = entries
    record.queueReview = review
  }

  /// Appends live `.queued` footer entries to a Gemini transcript, deduplicated against committed `USER_INPUT`.
  func geminiTranscript(for record: Record, limit: Int) async throws -> [TranscriptEntry] {
    guard let enrichment = record.enrichment else { throw SourceError.notSupported }
    var entries = try await enrichment.transcript(limit: limit, claude: claude, codex: codex, gemini: gemini)
    guard record.match.agent == .gemini, prompts[record.entry.socketKey] == nil,
          let screen = await plainScreen(record.entry)
    else { return entries }
    let messages = GeminiQueue.parse(screen)
    guard !messages.isEmpty else { return entries }
    let queued = GeminiQueue.entries(from: messages, timestamp: record.queueFirstSeen ?? configuration.now())
    entries.append(contentsOf: GeminiQueue.reconcile(queued: queued, with: entries))
    return entries
  }

  /// Sends `Alt+M` (`0x1B 0x6D`) to a verified live `agy` PTY only after atomically re-reading the live
  /// `tag 22` screen on the same zmx socket and confirming the exact reviewed queue digest and kernel PID.
  func deliver(_ review: QueueReview, sessionID: String, instance: UUID?) async throws {
    let record: Record
    do {
      record = try await writableRecord(for: sessionID)
    } catch {
      throw SessionRegistry.queueChanged
    }
    guard record.match.agent == .gemini,
          record.writable,
          record.instance == instance,
          record.queueReview == review,
          prompts[record.entry.socketKey] == nil
    else { throw SessionRegistry.queueChanged }
    let peer: any ZmxInputPeer
    do {
      peer = try await verifiedTerminal(for: record)
    } catch {
      throw SessionRegistry.queueChanged
    }
    try await TerminalInputCheck.current?.check(adapterReadsScreen: true)
    let expires = ContinuousClock.now + .milliseconds(250)
    try peer.inputIfVerified(
      Data(GeminiQueue.sendNowBytes.utf8),
      verifyScreen: { screen in
        let liveEntries = GeminiQueue.entries(from: GeminiQueue.parse(screen))
        guard QueueReview(turn: review.turn, entries: liveEntries) == review else {
          throw SessionRegistry.queueChanged
        }
      },
      validate: {
        guard let pid = record.match.agentPid,
              let expectedFacts = record.geminiKernelFacts,
              configuration.processFacts(pid) == expectedFacts,
              records[record.entry.socketKey]?.sessionID == record.sessionID,
              ContinuousClock.now < expires
        else { throw SessionRegistry.queueChanged }
      }
    )
  }
}

private extension ZmxSource.Record {
  mutating func clearQueue() {
    queueTurn = nil
    queueFirstSeen = nil
    queueEntries = []
    queueReview = nil
  }
}
