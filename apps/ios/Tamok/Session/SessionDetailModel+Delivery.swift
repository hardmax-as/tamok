import Foundation
import Observation
import TamokClient
import TamokProtocol
import UIKit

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
      existingIDs: Set(hostEntries.map(\.id)), promptRevision: session?.broadcastRevision, createdAt: deliveryNow()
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
    item.beginAttempt(at: deliveryNow())
    dismissedMessage = nil
    isSending = true
    if !persistedSends.contains(where: { $0 === item }) {
      persistedSends.append(item)
    }
    deferDraftSave = true
    let tookDraft = item.ownsDraft(text: draft, files: attachments)
    if tookDraft {
      restoredDraftID = nil
      draft = ""
      attachments.removeAll()
    }
    deferDraftSave = false
    let saved = saveComposerDraft()
    readingPosition.useChatPosition()
    follow.resume()
    // The user may leave the app mid-send: iOS gives the uploads and the text time to finish in the background
    // (TAM-182). When that time runs out, the attempt stops before its next step.
    let foreground = appIsActive ? foregroundGeneration : nil
    let background = backgroundTime.begin("Send message") { [weak item] in
      item?.expired = true
    }
    defer {
      background.end()
      isSending = false
      uploadStatus = nil
      reconcile()
    }
    do {
      let text = try await prepareSubmission(item, saved: saved, client: client)
      try await sendText(
        text,
        of: item,
        tookDraft: tookDraft,
        guardPrompt: background.isInBackground || foreground != foregroundGeneration,
        client: client
      )
      item.state = .delivered
      settleMirroredDraft(item)
      errorMessage = nil
      item.files.removeAll()
    } catch {
      fail(item, error, tookDraft: tookDraft)
    }
    saveComposerDraft()
    resumeReceiptLookups()
  }

  private func prepareSubmission(
    _ item: OutgoingMessage,
    saved: Bool,
    client: any HostClient
  ) async throws(ConnectionError) -> String {
    let failure = ConnectionError.server(.init(
      code: .refused, message: "The draft could not be saved on this phone.", noSessionInput: true
    ))
    guard saved else { throw failure }
    try await uploadRemainingFiles(of: item, client: client)
    try item.continueUnlessExpired()
    let text = AttachmentRules.message(text: item.draft, paths: item.paths)
    item.submittedText = text
    item.sentAt = deliveryNow()
    guard saveComposerDraft() else {
      item.submittedText = nil
      throw failure
    }
    return text
  }

  private func uploadRemainingFiles(of item: OutgoingMessage, client: any HostClient) async throws(ConnectionError) {
    while item.paths.count < item.files.count {
      try item.continueUnlessExpired()
      let index = item.paths.count + 1
      let total = item.files.count
      let file = item.files[item.paths.count]
      let multiChunk = file.data.count > WireLimits.attachmentChunkBytes
      uploadStatus = "Uploading \(index) of \(total)…"
      let onProgress: @Sendable (Double) async -> Void = { [weak self] fraction in
        guard multiChunk, fraction > 0, fraction < 1 else { return }
        let percent = Int((fraction * 100).rounded())
        await MainActor.run { [weak self] in
          self?.uploadStatus = "Uploading \(index) of \(total) (\(percent)%)…"
        }
      }
      var stored = try await client.uploadAttachment(
        name: file.name, data: file.data, sessionId: sessionId, progress: onProgress
      )
      if let path = file.repositoryPath, let target = file.repositoryTarget {
        uploadStatus = "Saving \(path)…"
        stored = try await client.storeAttachmentInRepository(
          storedName: stored.name, path: path, target: target, operationId: file.id.uuidString, sessionId: sessionId
        )
      }
      if file.isImage, let thumb = file.thumbnail {
        previews.rememberUploadedThumbnail(thumb, path: stored.path)
      }
      item.paths.append(stored.path)
      item.sizes[stored.path] = stored.byteCount
      saveComposerDraft()
    }
  }

  /// Unconfirmed when the text may be in the session; otherwise not sent, with the draft and files back in the
  /// composer.
  private func fail(_ item: OutgoingMessage, _ error: ConnectionError, tookDraft: Bool) {
    if item.submittedText != nil, error.mayHaveWrittenToSession {
      item.state = .unconfirmed
      if item.liveDraftID == liveDraft.id {
        liveDraft.stop(LiveDraftTracker.unconfirmed)
      }
      if case let .server(wire) = error, wire.noSessionInput == false {
        item.receiptRefusal = error.message
      }
      item.canCheckReceipt = !error.isHostAnswer
      if !item.canCheckReceipt {
        item.files.removeAll()
        item.unknownSince = deliveryNow()
      }
      errorMessage = nil
      return
    }
    markNotSent(item, error, restoreDraft: tookDraft)
    errorMessage = item.expired ? OutgoingMessage.expiredMessage : error.message
  }

  func markNotSent(_ item: OutgoingMessage, _ error: ConnectionError, restoreDraft: Bool) {
    guard item.earlierAttempt == nil else {
      return item.returnToEarlierAttempt(at: deliveryNow())
    }
    item.submittedText = nil
    item.canCheckReceipt = false
    if error.isHostAnswer {
      item.renewRequestId()
    }
    if case let .server(wire) = error, wire.code == .stalePrompt, wire.noSessionInput == true {
      item.state = .needsAttention
    } else {
      item.state = .failed
    }
    if restoreDraft, draft.isEmpty, attachments.isEmpty {
      deferDraftSave = true
      draft = item.draft
      attachments = item.files
      restoredDraftID = item.id
      deferDraftSave = false
    }
  }

  func settleMirroredDraft(_ item: OutgoingMessage) {
    if item.liveDraftID == liveDraft.id {
      liveDraft.reset()
    }
  }

  /// The text write, with the message's request ID.
  private func sendText(
    _ text: String, of item: OutgoingMessage, tookDraft: Bool, guardPrompt: Bool,
    client: any HostClient
  ) async throws(ConnectionError) {
    if guardPrompt {
      guard let revision = item.promptRevision, !item.interrupt, !liveDraft.mayHaveTyped else {
        throw .server(WireError(
          code: .stalePrompt,
          message: "Needs attention: review the current prompt.",
          noSessionInput: true
        ))
      }
      try await client.sendToPrompt(text, sessionId: sessionId, revision: revision, requestId: item.requestId)
    } else if tookDraft, sendsAsLiveDraft {
      let submission = liveSubmission(text: text)
      item.liveDraftID = submission.draft.id
      guard saveComposerDraft() else {
        item.submittedText = nil
        throw .server(.init(
          code: .refused,
          message: "The draft could not be saved on this phone.",
          noSessionInput: true
        ))
      }
      try await submitLiveDraft(
        submission.draft, typed: submission.typed, interrupt: item.interrupt, requestId: item.requestId
      )
    } else if item.interrupt {
      try await client.interruptAndSend(
        text, sessionId: sessionId, terminalInstance: session?.terminalInstance, requestId: item.requestId
      )
    } else {
      try await client.sendText(text, sessionId: sessionId, requestId: item.requestId)
    }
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

/// Time iOS gives a send that started in the foreground to finish after the user leaves the app (TAM-182).
protocol BackgroundTime: AnyObject {
  /// `expired` runs on the main actor when the time is up; the task has ended by then.
  func begin(_ name: String, expired: @escaping @MainActor @Sendable () -> Void) -> any BackgroundTimeTask
}

protocol BackgroundTimeTask: AnyObject {
  var isInBackground: Bool { get }
  /// Ends the task. Ending it again does nothing.
  func end()
}

/// `UIApplication.beginBackgroundTask`.
final class SystemBackgroundTime: BackgroundTime {
  func begin(_ name: String, expired: @escaping @MainActor @Sendable () -> Void) -> any BackgroundTimeTask {
    let task = SystemBackgroundTask()
    task.id = UIApplication.shared.beginBackgroundTask(withName: name) {
      expired()
      task.end()
    }
    return task
  }
}

final class SystemBackgroundTask: BackgroundTimeTask {
  var isInBackground: Bool {
    UIApplication.shared.applicationState != .active
  }

  var id = UIBackgroundTaskIdentifier.invalid

  func end() {
    guard id != .invalid else { return }
    UIApplication.shared.endBackgroundTask(id)
    id = .invalid
  }
}
