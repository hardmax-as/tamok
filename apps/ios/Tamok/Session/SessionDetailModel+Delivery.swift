import Foundation
import Observation
import TamokClient
import TamokProtocol

extension SessionDetailModel {
  var transcript: [TranscriptEntry] {
    let entries = hostEntries
    guard !outbox.isEmpty || !deliveredOrder.isEmpty else { return entries }
    let matched = matches(in: entries)
    let inflight = Dictionary(uniqueKeysWithValues: outbox.compactMap { item -> (String, TranscriptEntry)? in
      guard item.state == .sending, let hostID = matched[item.id] else { return nil }
      return (hostID, item.entry)
    })
    let order = deliveredOrder + outbox.compactMap { matched[$0.id] }
    let matchedIDs = Set(order)
    let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var seen = Set<String>()
    var orderedMatches = order.compactMap { hostID -> TranscriptEntry? in
      guard seen.insert(hostID).inserted else { return nil }
      return inflight[hostID] ?? byID[hostID]
    }.makeIterator()
    // Late incremental echoes may reach the phone out of order. Keep their host row slots, but
    // place our own messages into those slots in the order the user sent them.
    var rows = entries.map { entry in
      matchedIDs.contains(entry.id) ? orderedMatches.next() ?? entry : entry
    }
    // A later send can echo before an earlier send's receipt or transcript row. Insert the pending
    // message ahead of that later echo, using the original send order.
    for (index, item) in outbox.enumerated() where matched[item.id] == nil {
      let later = outbox.dropFirst(index + 1).compactMap { matched[$0.id] }.first ?? item.followedByHostID
      if let later, let position = rows.firstIndex(where: { $0.id == later || $0.id == inflight[later]?.id }) {
        rows.insert(item.entry, at: position)
      } else {
        rows.append(item.entry)
      }
    }
    return rows
  }

  var hostEntries: [TranscriptEntry] {
    store.transcript(for: sessionId)
  }

  /// A transcript echo can race the write receipt. Consume each new host row at most once, in send order.
  func matches(in entries: [TranscriptEntry]) -> [String: String] {
    var claimed = Set(deliveredOrder)
    var matches: [String: String] = [:]
    for item in outbox {
      if let entry = entries.first(where: { !claimed.contains($0.id) && item.matches($0) }) {
        claimed.insert(entry.id)
        matches[item.id] = entry.id
      }
    }
    return matches
  }

  func sendFromComposer(interrupt: Bool) async {
    guard client != nil else { return }
    reconcile()
    if let previous = outbox.last(where: { $0.isRetry(of: draft, files: attachments, interrupt: interrupt) }) {
      await retry(previous.id)
      return
    }
    let item = OutgoingMessage(
      draft: draft,
      files: attachments,
      interrupt: interrupt,
      existingIDs: Set(hostEntries.map(\.id)),
      createdAt: deliveryNow()
    )
    outbox.append(item)
    await deliver(item)
  }

  /// Retry on a message that was not sent.
  func retry(_ id: String) async {
    reconcile()
    guard let item = outbox.first(where: { $0.id == id }), item.canRetry, canDeliverNow else { return }
    moveToEnd(item)
    await deliver(item)
  }

  /// Send again on a message nobody can confirm, after the user accepted that the agent may get it twice.
  func sendAgain(_ id: String) async {
    reconcile()
    guard let item = outbox.first(where: { $0.id == id }), item.isUnknown, canDeliverNow else { return }
    item.rememberEarlierAttempt()
    // Without an answer the request keeps its ID: a host that did write it answers from memory instead of writing it
    // again. An answered ID would only repeat that answer.
    if !item.canCheckReceipt {
      item.renewRequestId()
    }
    moveToEnd(item)
    await deliver(item)
  }

  /// Another attempt comes after everything sent or received since the first one.
  private func moveToEnd(_ item: OutgoingMessage) {
    item.existingIDs.formUnion(hostEntries.map(\.id))
    item.followedByHostID = nil
    outbox.removeAll { $0 === item }
    outbox.append(item)
    if persistedSends.contains(where: { $0 === item }) {
      persistedSends.removeAll { $0 === item }
      persistedSends.append(item)
    }
  }

  /// A new message, or another attempt at an earlier one, can go out now. One that was sent with Stop goes out as an
  /// ordinary message when the agent has stopped since; the host presses Esc only for an agent that works.
  var canDeliverNow: Bool {
    canCompose && isLive && !isSending
  }

  private func deliver(_ item: OutgoingMessage) async {
    guard let client else { return }
    item.beginAttempt(at: deliveryNow(), recipient: session.map { TextRecipient($0) })
    dismissedMessage = nil
    errorMessage = nil
    isSending = true
    if !persistedSends.contains(where: { $0 === item }) {
      persistedSends.append(item)
    }
    takeDraft(for: item)
    let saved = saveComposerDraft()
    readingPosition.useChatPosition()
    follow.resume()
    // The user may leave the app mid-send: iOS gives the uploads and the text time to finish in the background
    // (TAM-182). When that time runs out, the attempt stops before its next step.
    let foreground = appIsActive ? foregroundGeneration : nil
    let background = backgroundTime.begin(uploads: !item.files.isEmpty) { [weak item] in
      item?.expired = true
      // The host keeps the part it has, and Retry continues there.
      item?.uploading?.cancel()
    }
    defer {
      background.end(delivered: item.state == .delivered)
      item.upload = nil
      isSending = false
      reconcile()
    }
    do {
      let text = try await prepareSubmission(item, saved: saved, background: background, client: client)
      let leftTheApp = background.isInBackground || foreground != foregroundGeneration
      try await sendText(text, of: item, recipient: leftTheApp ? item.recipient : nil, client: client)
      item.state = .delivered
      settleMirroredDraft(item)
      item.files.removeAll()
    } catch {
      fail(item, error)
    }
    saveComposerDraft()
    resumeReceiptLookups()
  }

  /// The message's bubble holds its text and files from here on; the composer is free for the next one.
  private func takeDraft(for item: OutgoingMessage) {
    guard item.ownsDraft(text: draft, files: attachments) else { return }
    if liveDraft.instance != nil {
      item.liveDraftID = liveDraft.id
    }
    deferDraftSave = true
    draft = ""
    attachments.removeAll()
    deferDraftSave = false
  }

  private func prepareSubmission(
    _ item: OutgoingMessage,
    saved: Bool,
    background: any BackgroundTimeTask,
    client: any HostClient
  ) async throws(ConnectionError) -> String {
    guard saved else { throw Self.draftNotSaved }
    try await uploadFiles(of: item, background: background, client: client)
    if !isLive {
      // Nothing of the text went out yet, so a connection that drops here only delays it.
      _ = await client.waitUntilLive()
    }
    try item.continueUnlessExpired()
    let text = AttachmentRules.message(text: item.draft, paths: item.paths)
    item.submittedText = text
    item.sentAt = deliveryNow()
    guard saveComposerDraft() else {
      item.submittedText = nil
      throw Self.draftNotSaved
    }
    item.upload = nil
    return text
  }

  private static let draftNotSaved = ConnectionError.server(.init(
    code: .refused, message: "The draft could not be saved on this phone.", noSessionInput: true
  ))

  /// Unconfirmed when the text may be in the session; otherwise not sent. Either way the bubble says so, and keeps the
  /// text and files.
  private func fail(_ item: OutgoingMessage, _ error: ConnectionError) {
    guard item.submittedText != nil, error.mayHaveWrittenToSession else {
      return markNotSent(item, error)
    }
    item.state = .unconfirmed
    if item.liveDraftID == liveDraft.id {
      liveDraft.stop(LiveDraftTracker.unconfirmed)
    }
    if case let .server(wire) = error, wire.noSessionInput == false {
      item.receiptRefusal = error.message
    }
    item.canCheckReceipt = !error.isHostAnswer
    if item.isUnknown {
      item.unknownSince = deliveryNow()
    }
  }

  func markNotSent(_ item: OutgoingMessage, _ error: ConnectionError) {
    guard item.earlierAttempt == nil else {
      return item.returnToEarlierAttempt(at: deliveryNow())
    }
    item.receiptRefusal = item.expired && !error.isHostAnswer
      ? OutgoingMessage.expiredMessage
      : OutgoingMessage.notSentReason(error, whileUploading: item.submittedText == nil && !item.files.isEmpty)
    item.submittedText = nil
    item.canCheckReceipt = false
    if error.isHostAnswer {
      item.renewRequestId()
    }
    item.state = .failed
  }

  func settleMirroredDraft(_ item: OutgoingMessage) {
    if item.liveDraftID == liveDraft.id {
      liveDraft.reset()
    }
  }

  /// The text write, with the message's request ID. `recipient`: set when the user left the app since the tap, so the
  /// text only goes to the conversation they saw. The host checks that again when it types.
  private func sendText(
    _ text: String, of item: OutgoingMessage, recipient: TextRecipient?, client: any HostClient
  ) async throws(ConnectionError) {
    if let recipient {
      try requireRecipient(recipient)
    }
    let request = ComposerRequest(id: item.requestId, recipient: recipient)
    if sendsAsLiveDraft {
      // The terminal's input line shows text from this composer, so the host replaces that line.
      let submission = liveSubmission(text: text)
      item.liveDraftID = submission.draft.id
      guard saveComposerDraft() else {
        item.submittedText = nil
        throw Self.draftNotSaved
      }
      try await submitLiveDraft(
        submission.draft, typed: submission.typed, interrupt: item.interrupt, request: request
      )
    } else if item.interrupt {
      try await client.interruptAndSend(
        text, sessionId: sessionId, terminalInstance: session?.terminalInstance, request: request
      )
    } else {
      try await client.sendText(text, sessionId: sessionId, request: request)
    }
  }

  private func requireRecipient(_ recipient: TextRecipient) throws(ConnectionError) {
    guard let session else {
      throw .server(WireError(code: .unknownSession, message: "No such session", noSessionInput: true))
    }
    guard !session.isPermissionPending else {
      throw .server(WireError(
        code: .refused, message: "The agent is waiting for an answer. Answer it, then tap Retry.", noSessionInput: true
      ))
    }
    guard !recipient.isReplaced(in: session) else { throw .server(TextRecipient.replaced) }
  }
}

extension ConnectionError {
  /// The host answered the write, and keeps that answer for its request ID.
  var isHostAnswer: Bool {
    if case .server = self {
      true
    } else {
      false
    }
  }
}
