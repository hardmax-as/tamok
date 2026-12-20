import Foundation
import TamokProtocol

// MARK: - Heartbeat and transcript health (TAM-179)

/// The heartbeat pings the host and closes a silent socket. It also asks again for a subscribed transcript
/// that stopped following its session (`HostStore.staleTranscripts`), and a transcript frame the app could not
/// read at all is shown as an error in its chat and asked for again. Asking again is an ordinary `subscribe`,
/// which every host answers with a full replace, at most once per `transcriptResyncEvery` per session.
extension HostConnection {
  struct TranscriptAsk: Equatable {
    var subscribedAt: Date
    var resyncedAt: Date?
  }

  func askAgainForStaleTranscripts() async {
    let ids = subscriptions.filter(\.value.transcript).map(\.key).sorted()
    guard !ids.isEmpty else { return }
    let stale = await store.staleTranscripts(
      among: ids,
      subscribedAt: transcriptAsks.mapValues(\.subscribedAt),
      at: now(),
      quiet: Self.seconds(configuration.transcriptQuiet)
    )
    for id in stale {
      await askAgainForTranscript(id)
    }
  }

  /// Receive errors that skip one frame instead of closing: a frame this app version cannot read, and a damaged
  /// transcript, which is shown in its chat and asked for again.
  func skips(_ error: ConnectionError) async -> Bool {
    switch error {
    case .undecodableFrame, .frameTooLarge:
      return true
    case let .damagedTranscript(sessionId):
      await transcriptDamaged(sessionId)
      return true
    default:
      return false
    }
  }

  func apply(_ frame: ServerFrame, partial: Bool, at time: Date) async {
    if case let .transcriptPage(page) = frame {
      guard pageRequests[page.sessionId] == page.requestId else { return }
      if partial {
        await store.earlierFailed(
          page.sessionId,
          message: "Earlier messages were only partially received. Retry to load this page."
        )
      } else {
        await store.apply(frame, at: time)
      }
    } else if partial, case let .transcript(id, entries, replace) = frame {
      await store.applyPartialTranscript(id, entries: entries, replace: replace, at: time)
      await askAgainForTranscript(id)
    } else {
      await apply(frame, at: time, generation: generation)
    }
  }

  /// A transcript frame for `sessionId` that could not be read: say so in the chat and ask for it again.
  func transcriptDamaged(_ sessionId: String) async {
    let error = WireError(code: .tooLarge, message: "Part of this conversation could not be read. Loading it again.")
    await store.apply(.transcriptUnavailable(TranscriptUnavailable(sessionId: sessionId, error: error)), at: now())
    await askAgainForTranscript(sessionId)
  }

  /// Sends the session's `subscribe` again, so the host starts its transcript over with a full replace.
  func askAgainForTranscript(_ sessionId: String) async {
    guard let subscription = subscriptions[sessionId], subscription.transcript else { return }
    let now = now()
    if let last = transcriptAsks[sessionId]?.resyncedAt,
       now.timeIntervalSince(last) < Self.seconds(configuration.transcriptResyncEvery)
    {
      return
    }
    transcriptAsks[sessionId, default: TranscriptAsk(subscribedAt: now)].resyncedAt = now
    await store.beginTranscriptSync(sessionId)
    await sendIfConnected(
      .subscribe(sessionId: sessionId, transcript: subscription.transcript, screen: subscription.screen)
    )
  }

  func restoreSubscriptions(on transport: any HostTransport) async throws(ConnectionError) {
    for (sessionId, subscription) in subscriptions.sorted(by: { $0.key < $1.key }) {
      transcriptAsks[sessionId] = TranscriptAsk(subscribedAt: now())
      if subscription.transcript {
        await store.beginTranscriptSync(sessionId)
      }
      try await transport.send(
        .subscribe(sessionId: sessionId, transcript: subscription.transcript, screen: subscription.screen)
      )
    }
  }

  static func seconds(_ duration: Duration) -> TimeInterval {
    Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
  }
}
