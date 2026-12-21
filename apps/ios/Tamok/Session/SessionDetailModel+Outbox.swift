import Foundation
import TamokClient
import TamokProtocol

extension SessionDetailModel {
  /// Reconciles matched outbox sends against `hostEntries` and prunes stale unmatchable items.
  ///
  /// Only an actively `.sending` item holds back later matched items; `.unconfirmed`, `.failed`
  /// or unmatched `.delivered` items never head-of-line block later matched sends
  /// from retiring. Earlier unresolved items remember the first retired host entry after them so
  /// they keep their position if they are still recent and preserve send order if they echo later.
  func reconcile() {
    let entries = hostEntries
    let matched = matches(in: entries)
    let firstSending = outbox.firstIndex { $0.state == .sending } ?? outbox.endIndex
    let finishedIndices = outbox.indices.prefix(upTo: firstSending).filter { matched[outbox[$0].id] != nil }

    var consumed: [String] = []
    var completed = Set<String>()
    for index in finishedIndices {
      let item = outbox[index]
      guard let hostID = matched[item.id] else { continue }
      consumed.append(hostID)
      completed.insert(item.id)
      settleMirroredDraft(item)
      recordDeliveredOrder(hostID, before: item.followedByHostID)
      for earlier in outbox[..<index] where matched[earlier.id] == nil {
        if earlier.followedByHostID == nil || earlier.followedByHostID == item.followedByHostID {
          earlier.followedByHostID = hostID
        }
      }
    }

    deliveredIDs.formIntersection(entries.map(\.id))
    deliveredIDs.formUnion(consumed)

    let now = deliveryNow()
    let staleItems = outbox.filter {
      !completed.contains($0.id) && matched[$0.id] == nil && $0.isStale(hostEntries: entries, now: now)
    }
    for item in staleItems {
      settleMirroredDraft(item)
    }
    let stale = Set(staleItems.map(\.id))
    let removed = completed.union(stale)
    if !removed.isEmpty {
      outbox.removeAll { removed.contains($0.id) }
      persistedSends.removeAll { removed.contains($0.id) }
    }
    if !consumed.isEmpty || !stale.isEmpty {
      deliveredOrder = Array(deliveredOrder.suffix(HostStore.maxTranscriptEntries))
      saveComposerDraft()
    }
    for item in outbox {
      item.existingIDs.formUnion(consumed)
    }
  }

  /// A dismissed message that may not have arrived, and its place in the outbox.
  struct DismissedMessage {
    let item: OutgoingMessage
    let index: Int
  }

  /// Removes a non-sending outbox item on explicit user tap and persists the cleaned outbox locally without touching
  /// the remote session. Its text and files stay recoverable with Undo until the next send.
  func dismissOutgoing(_ id: String) {
    guard let index = outbox.firstIndex(where: { $0.id == id }), outbox[index].state != .sending else { return }
    let item = outbox[index]
    dismissedMessage = item.state == .delivered ? nil : DismissedMessage(item: item, index: index)
    if item.state != .failed {
      // A message that was not sent may still be in the terminal's input line. The next one replaces it there.
      settleMirroredDraft(item)
    }
    outbox.removeAll { $0.id == id }
    persistedSends.removeAll { $0.id == id }
    saveComposerDraft()
  }

  /// Puts the last dismissed message back where it was. Never sends it.
  func undoDismiss() {
    guard let dismissed = dismissedMessage else { return }
    dismissedMessage = nil
    outbox.insert(dismissed.item, at: min(dismissed.index, outbox.count))
    persistedSends.insert(dismissed.item, at: min(dismissed.index, persistedSends.count))
    reconcile()
    saveComposerDraft()
    resumeReceiptLookups()
  }

  /// Edit on a message that was not sent: its text and files go back to the composer, before anything already there,
  /// and the bubble goes away.
  func editOutgoing(_ id: String) {
    guard let item = outbox.first(where: { $0.id == id }), item.canRetry else { return }
    // A draft from an earlier version may already hold the same files.
    let files = item.files.filter { file in !attachments.contains { $0.id == file.id } }
    guard files.count + attachments.count <= WireLimits.maxAttachmentsPerMessage else {
      errorMessage = "A message can carry at most \(WireLimits.maxAttachmentsPerMessage) files."
      return
    }
    outbox.removeAll { $0.id == id }
    persistedSends.removeAll { $0.id == id }
    deferDraftSave = true
    draft = [item.draft, draft].filter { !$0.isEmpty }.joined(separator: "\n\n")
    attachments = files + attachments
    deferDraftSave = false
    saveComposerDraft()
  }

  /// The Changes tab has its own commit box; it shows the composer's bars only when they have something to say.
  var hasNotice: Bool {
    errorMessage != nil || undecidedMessage != nil
  }

  /// The newest message the user has to decide about, for a tab that does not show its bubble.
  var undecidedMessage: OutgoingMessage? {
    outbox.last { $0.canRetry || $0.isUnknown }
  }

  private func recordDeliveredOrder(_ hostID: String, before anchor: String?) {
    deliveredOrder.removeAll { $0 == hostID }
    if let anchor, let position = deliveredOrder.firstIndex(of: anchor) {
      deliveredOrder.insert(hostID, at: position)
    } else {
      deliveredOrder.append(hostID)
    }
  }
}
