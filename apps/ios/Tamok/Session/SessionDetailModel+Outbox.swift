import Foundation
import TamokClient
import TamokProtocol

extension SessionDetailModel {
  /// Reconciles matched outbox sends against `hostEntries` and prunes stale unmatchable items.
  ///
  /// Only an actively `.sending` item holds back later matched items; `.unconfirmed`, `.failed`,
  /// `.needsAttention`, or unmatched `.delivered` items never head-of-line block later matched sends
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
      if let restoredDraftID, removed.contains(restoredDraftID) {
        self.restoredDraftID = nil
      }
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

  /// Removes a non-sending outbox item (`.unconfirmed`, `.failed`, `.needsAttention`) on explicit
  /// user tap and persists the cleaned outbox locally without touching the remote session. Text that is not in the
  /// composer either stays recoverable with Undo until the next send.
  func dismissOutgoing(_ id: String) {
    guard let index = outbox.firstIndex(where: { $0.id == id }), outbox[index].state != .sending else { return }
    let item = outbox[index]
    let losesText = item.state != .delivered && !item.ownsDraft(text: draft, files: attachments)
    dismissedMessage = losesText ? DismissedMessage(item: item, index: index) : nil
    settleMirroredDraft(item)
    outbox.removeAll { $0.id == id }
    persistedSends.removeAll { $0.id == id }
    if restoredDraftID == id {
      restoredDraftID = nil
    }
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

  private func recordDeliveredOrder(_ hostID: String, before anchor: String?) {
    deliveredOrder.removeAll { $0 == hostID }
    if let anchor, let position = deliveredOrder.firstIndex(of: anchor) {
      deliveredOrder.insert(hostID, at: position)
    } else {
      deliveredOrder.append(hostID)
    }
  }
}
