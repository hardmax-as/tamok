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

  /// Removes a non-sending outbox item (`.unconfirmed`, `.failed`, `.needsAttention`) on explicit
  /// user tap and persists the cleaned outbox locally without touching the remote session.
  func dismissOutgoing(_ id: String) {
    guard let item = outbox.first(where: { $0.id == id }), item.state != .sending else { return }
    settleMirroredDraft(item)
    outbox.removeAll { $0.id == id }
    persistedSends.removeAll { $0.id == id }
    if restoredDraftID == id {
      restoredDraftID = nil
    }
    saveComposerDraft()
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
