import Foundation
import TamokClient
import TamokProtocol

/// Finds out by itself what happened to a message whose answer was lost: the connection dropped after the write, iOS
/// suspended the app, or the app was closed. It asks the host about the original request, which is a read. It never
/// sends the message again; that always takes a tap.
///
/// One lookup runs at a time. A lookup the connection swallowed is followed by a pause that grows to `maxPause`, and
/// the pause outlives a reconnect, so a flapping network cannot turn into a stream of lookups.
extension SessionDetailModel {
  struct ReceiptLookups {
    static let maxPause = 15

    var task: Task<Void, Never>?
    /// Lookups in a row without any answer from the host.
    var failures = 0
    var sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    /// 1, 2, 4, 8, then 15 seconds.
    var pause: Duration {
      .seconds(min(1 << min(max(failures - 1, 0), 4), Self.maxPause))
    }
  }

  /// Starts looking up receipts unless that already runs. Called when a send ends without an answer, when the host is
  /// live again, and when the app returns to the foreground.
  func resumeReceiptLookups() {
    guard receiptLookups.task == nil, nextReceiptLookup != nil else { return }
    receiptLookups.task = Task { [weak self] in await self?.runReceiptLookups() }
  }

  /// The message to ask about next; nil when there is none, or when the host cannot be asked now.
  private var nextReceiptLookup: OutgoingMessage? {
    guard client != nil, isLive, appIsActive else { return nil }
    return outbox.filter(\.awaitsReceipt).min { $0.unknownReceipts < $1.unknownReceipts }
  }

  private func runReceiptLookups() async {
    defer { receiptLookups.task = nil }
    while let item = nextReceiptLookup {
      await lookUpReceipt(item)
      let pause: Duration
      if receiptLookups.failures > 0 {
        pause = receiptLookups.pause
      } else if item.awaitsReceipt {
        // The host may still be writing it: ask again shortly.
        pause = .seconds(2 * item.unknownReceipts)
      } else {
        continue
      }
      do {
        try await receiptLookups.sleep(pause)
      } catch {
        return
      }
    }
  }

  /// One lookup of the original request. Never writes to the session.
  func lookUpReceipt(_ item: OutgoingMessage) async {
    guard let client, item.awaitsReceipt else { return }
    let connection = store.liveID
    let answer: ConnectionError?
    do {
      try await client.checkSendReceipt(originalId: item.requestId)
      answer = nil
    } catch {
      answer = error
    }
    if answer == nil || answer?.isHostAnswer == true {
      receiptLookups.failures = 0
    } else {
      receiptLookups.failures += 1
    }
    // Its transcript row may have arrived meanwhile, or the user dismissed it.
    if item.awaitsReceipt, outbox.contains(where: { $0 === item }) {
      settle(item, receipt: answer)
      reconcile()
      saveComposerDraft()
    }
    // The host answers a lookup from memory, so silence means a dead socket, or a slow write ahead of the lookup on a
    // healthy one. Replace an idle socket now instead of waiting for the heartbeat; one that other work waits on is
    // only probed.
    if answer == .timeout, isLive, store.liveID == connection, !isSending {
      await client.ensureConnectedAfterForeground(fromBackground: true)
    }
  }

  private func settle(_ item: OutgoingMessage, receipt error: ConnectionError?) {
    guard let error else {
      item.state = .delivered
      settleMirroredDraft(item)
      item.canCheckReceipt = false
      item.files.removeAll()
      return
    }
    guard case let .server(wire) = error else { return }
    switch wire.noSessionInput {
    case true?:
      // Text that appears under a running dictation would be sent along with it.
      markNotSent(item, error, restoreDraft: !voiceDictating)
      if item.state != .unconfirmed {
        item.receiptRefusal = error.message
      }
    case false?:
      item.canCheckReceipt = false
      item.files.removeAll()
      item.receiptRefusal = error.message
    case nil:
      item.unknownReceipts += 1
    }
    if item.isUnknown {
      item.unknownSince = deliveryNow()
    }
  }
}
