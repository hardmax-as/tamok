import Foundation
import TamokProtocol

/// "Load earlier" (TAM-179): older transcript entries on demand, newest first, one frame per page.
///
/// The subscription reads a 4 MiB tail. A page reads the transcript again with a wider tail (8, 16, 32, then
/// 64 MiB from the end) until the entry the app holds as its oldest is found with something before it, and sends
/// the newest of the entries before it that fit one frame. Pages never overlap because every page holds only
/// entries older than its `before`. Past 64 MiB from the end the host reads no further and says so with
/// `hasEarlier: false`.
enum TranscriptPaging {
  static let windows = [8, 16, 32, 64].map { $0 * 1024 * 1024 }
  static let maxEntries = 100
  /// Enough for any tail the windows read; the parsers keep the last `limit` entries.
  static let readAllLimit = 50000

  enum Older: Equatable {
    case entries([TranscriptEntry], reachedStart: Bool)
    /// Nothing before `before` in this tail, but the file goes further back: read a wider tail.
    case widen
    /// `before` is not in the transcript (it was rewritten, or it lies beyond what the host reads).
    case missing
  }

  /// The entries older than `before` in one read. `wholeFile` says the read started at the beginning; on the
  /// widest read the host goes no further, so that read counts as the start.
  static func older(than before: String?, in all: [TranscriptEntry], wholeFile: Bool, widest: Bool) -> Older {
    let start = wholeFile || widest
    guard let before else { return .entries(all, reachedStart: start) }
    guard let index = all.firstIndex(where: { $0.id == before }) else { return start ? .missing : .widen }
    if index == 0, !start {
      return .widen
    }
    return .entries(Array(all[..<index]), reachedStart: start)
  }

  /// The newest of `older` that fit one frame of at most `limit` bytes and `maxEntries` entries.
  static func page(
    requestId: String, sessionId: String, before: String?, older: [TranscriptEntry], reachedStart: Bool,
    limit: Int = WireLimits.maxFrameBytes
  ) throws -> TranscriptPage {
    var page = TranscriptPage(
      requestId: requestId,
      sessionId: sessionId,
      before: before,
      entries: [],
      hasEarlier: false
    )
    let budget = limit - TranscriptFrameBudget.encodedSize(ServerFrame.transcriptPage(page))
    var kept: [TranscriptEntry] = []
    var size = 0
    for entry in older.reversed() {
      guard kept.count < maxEntries else { break }
      let capped = SubscriptionStreams.capped(entry)
      guard let fitted = TranscriptFrameBudget.fitted(capped, maxBytes: budget) else {
        if !kept.isEmpty {
          break
        }
        throw WireError(code: .tooLarge, message: "This earlier message exceeds the page limit.")
      }
      let added = TranscriptFrameBudget.encodedSize(fitted) + (kept.isEmpty ? 0 : 1)
      guard size + added <= budget else { break }
      kept.append(fitted)
      size += added
    }
    page.entries = kept.reversed()
    page.hasEarlier = kept.count < older.count || !reachedStart
    return page
  }
}

extension SessionRegistry {
  /// One page of entries older than `before` (nil: the newest page). Reads only.
  func transcriptPage(sessionID: String, before: String?, requestId: String) async throws -> TranscriptPage {
    for window in TranscriptPaging.windows {
      let report = TranscriptReading.Report()
      let all = try await TranscriptReading.$tailBytes.withValue(window) {
        try await TranscriptReading.$report.withValue(report) {
          try await transcript(sessionID: sessionID, limit: TranscriptPaging.readAllLimit)
        }
      }
      let widest = window == TranscriptPaging.windows.last
      switch TranscriptPaging.older(than: before, in: all, wholeFile: report.wholeFile ?? true, widest: widest) {
      case .widen:
        continue
      case .missing:
        throw WireError(code: .notSupported, message: "Those messages are no longer in this conversation's transcript.")
      case let .entries(older, reachedStart):
        return try TranscriptPaging.page(
          requestId: requestId, sessionId: sessionID, before: before, older: older, reachedStart: reachedStart
        )
      }
    }
    throw WireError(code: .notSupported, message: "Those messages are no longer in this conversation's transcript.")
  }

  /// Every session whose transcript the host reads can page it (TAM-179).
  func decorateTranscriptPages(_ next: inout [String: SessionSummary]) {
    for (id, row) in next where row.capabilities.contains(.readTranscript) {
      next[id]?.capabilities.insert(.readTranscriptPages)
    }
  }
}
