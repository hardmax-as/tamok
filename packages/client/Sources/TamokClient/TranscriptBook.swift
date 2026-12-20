import Foundation
import TamokProtocol

/// What the app knows about each subscribed transcript beyond its entries (TAM-179): whether the host has sent
/// it at all, when the last transcript frame arrived, and the host's reason when it cannot send it. Lets the chat
/// tell "loading" from "no messages yet" from "could not load", and lets the connection notice a transcript that
/// stopped following its session.
public struct TranscriptBook: Equatable, Sendable {
  public enum State: Equatable, Sendable {
    /// No transcript frame since the chat opened or the user asked to retry.
    case loading
    /// At least one transcript frame arrived; the entries may still be empty.
    case loaded
    /// Readable entries are visible. Only a complete replacement can clear the missing history.
    case partial
    /// The host (or this app, for a frame it could not read) says why the transcript cannot be shown.
    case unavailable(message: String)
  }

  /// "Load earlier" (TAM-179): whether older entries can be asked for, and how the last ask went.
  public enum Earlier: Equatable, Sendable {
    /// Not asked yet: the control is offered.
    case unknown
    /// The last page said there is more.
    case available
    /// The start of the transcript, or the most the host or this app keeps, is reached. Not `.none`, which reads as
    /// an empty optional.
    case exhausted
    case loading
    case failed(message: String)
  }

  private var incomplete = Set<String>()
  private var syncing = Set<String>()
  private var syncedRevisions: [String: UInt64] = [:]
  private var states: [String: State] = [:]
  private(set) var receivedAt: [String: Date] = [:]
  private var earlier: [String: Earlier] = [:]
  /// Sessions holding entries from earlier pages, which replaces and the entry cap must keep.
  private(set) var paged: Set<String> = []
  /// Requests whose page arrived, so the connection can tell an unreadable page from an empty one.
  private var answered: Set<String> = []

  public init() {}

  public func state(for sessionId: String) -> State {
    states[sessionId] ?? .loading
  }

  /// True when the chat is waiting for its initial transcript or an in-flight sync/refresh.
  public func isSyncing(for sessionId: String) -> Bool {
    syncing.contains(sessionId) || state(for: sessionId) == .loading
  }

  /// Increments each time a sync cycle finishes with a confirmed loaded transcript frame.
  public func syncedRevision(for sessionId: String) -> UInt64 {
    syncedRevisions[sessionId] ?? 0
  }

  /// When the last transcript frame for `sessionId` arrived by this device's clock.
  public func lastReceivedAt(for sessionId: String) -> Date? {
    receivedAt[sessionId]
  }

  mutating func beginSync(_ sessionId: String) {
    syncing.insert(sessionId)
  }

  mutating func endSync(_ sessionId: String) {
    syncing.remove(sessionId)
  }

  mutating func partial(_ id: String, at now: Date) {
    incomplete.insert(id)
    syncing.remove(id)
    states[id] = .partial
    receivedAt[id] = now
  }

  mutating func received(_ sessionId: String, replace: Bool, at now: Date) {
    let wasLoading = states[sessionId] == nil || states[sessionId] == .loading
    let wasSyncing = syncing.contains(sessionId)
    let wasImpaired = states[sessionId] != nil && states[sessionId] != .loaded
    if replace {
      incomplete.remove(sessionId)
    }
    let next: State = incomplete.contains(sessionId) ? .partial : .loaded
    states[sessionId] = next
    receivedAt[sessionId] = now
    if replace || wasLoading {
      syncing.remove(sessionId)
      if next == .loaded, wasLoading || wasSyncing || wasImpaired {
        syncedRevisions[sessionId, default: 0] &+= 1
      }
    }
  }

  mutating func unavailable(_ value: TranscriptUnavailable) {
    let message = WireLimits.truncate(value.error.message, to: WireLimits.maxPreviewCharacters)
    syncing.remove(value.sessionId)
    states[value.sessionId] = .unavailable(message: message)
  }

  mutating func retrying(_ sessionId: String) {
    syncing.insert(sessionId)
    states[sessionId] = incomplete.contains(sessionId) ? .partial : nil
  }

  mutating func remove(_ sessionId: String) {
    incomplete.remove(sessionId)
    syncing.remove(sessionId)
    syncedRevisions[sessionId] = nil
    states[sessionId] = nil
    receivedAt[sessionId] = nil
    earlier[sessionId] = nil
    paged.remove(sessionId)
  }

  public func earlier(for sessionId: String) -> Earlier {
    earlier[sessionId] ?? .unknown
  }

  func isPaged(_ sessionId: String) -> Bool {
    paged.contains(sessionId)
  }

  func wasAnswered(_ requestId: String) -> Bool {
    answered.contains(requestId)
  }

  mutating func loadingEarlier(_ sessionId: String) {
    earlier[sessionId] = .loading
  }

  mutating func earlierFailed(_ sessionId: String, message: String) {
    earlier[sessionId] = .failed(message: WireLimits.truncate(message, to: WireLimits.maxPreviewCharacters))
  }

  mutating func pageArrived(_ page: TranscriptPage, hasEarlier: Bool, added: Bool) {
    if answered.count >= 256 {
      answered.removeAll()
    }
    answered.insert(String(page.requestId.prefix(128)))
    earlier[page.sessionId] = hasEarlier ? .available : .exhausted
    if added {
      paged.insert(page.sessionId)
    }
  }

  /// A replace that no longer meets the paged history: what was paged is gone, so the control is offered again.
  mutating func pagedHistoryDropped(_ sessionId: String) {
    paged.remove(sessionId)
    earlier[sessionId] = nil
  }
}

public extension HostStore {
  func transcriptState(for sessionId: String) -> TranscriptBook.State {
    transcriptBook.state(for: sessionId)
  }

  func isTranscriptSyncing(for sessionId: String) -> Bool {
    transcriptBook.isSyncing(for: sessionId)
  }

  func transcriptSyncedRevision(for sessionId: String) -> UInt64 {
    transcriptBook.syncedRevision(for: sessionId)
  }

  func transcriptLastReceivedAt(for sessionId: String) -> Date? {
    transcriptBook.lastReceivedAt(for: sessionId)
  }

  /// Marks `sessionId` as waiting for a fresh transcript frame without hiding cached messages.
  func beginTranscriptSync(_ sessionId: String) {
    transcriptBook.beginSync(sessionId)
  }

  func endTranscriptSync(_ sessionId: String) {
    transcriptBook.endSync(sessionId)
  }

  /// Retry: shows "Loading transcript…" again until the next transcript frame or error.
  func retryTranscript(_ sessionId: String) {
    transcriptBook.retrying(sessionId)
  }

  /// Subscribed transcripts that stopped following their session: nothing arrived for `quiet` (by this
  /// device's clock), while the session's last activity is at least `quiet` newer than its newest entry (both by
  /// the host's clock). A transcript that never arrived counts once `quiet` has passed since subscribing.
  func staleTranscripts(
    among sessionIds: [String], subscribedAt: [String: Date], at now: Date, quiet: TimeInterval
  ) -> [String] {
    sessionIds.filter { id in
      guard let session = sessions[id], session.capabilities.contains(.readTranscript) else { return false }
      guard let lastFrame = transcriptBook.receivedAt[id] else {
        return now.timeIntervalSince(subscribedAt[id] ?? now) >= quiet
      }
      guard now.timeIntervalSince(lastFrame) >= quiet,
            let newest = transcripts[id]?.compactMap(\.timestamp).max() else { return false }
      let activity = session.inboxRow?.lastActivityAt ?? session.updatedAt
      return activity.timeIntervalSince(newest) >= quiet
    }
  }
}
