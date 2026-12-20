import Foundation
import TamokProtocol

/// A transcript frame the app could not use as a whole (TAM-179): too large, or with an entry this app version
/// cannot decode. Rather than dropping every entry with it, the readable entries are kept; when none can be
/// read, the session is named so the connection can show the error and fetch the transcript again.
nonisolated enum TranscriptSalvage {
  enum Outcome: Equatable {
    /// The frame with every entry that could be read.
    case partial(ServerFrame)
    /// A transcript frame for this session, with nothing usable in it.
    case damaged(sessionId: String)
  }

  private struct Envelope: Decodable {
    let transcript: Body
  }

  /// `ServerFrame.transcriptPage`'s one unlabelled value is keyed `_0`.
  private struct PageEnvelope: Decodable {
    let transcriptPage: [String: PageBody]
  }

  private struct PageBody: Decodable {
    let requestId: String
    let sessionId: String
  }

  private struct Body: Decodable {
    let sessionId: String
    let replace: Bool?
    let entries: [Lossy]?
  }

  private struct Lossy: Decodable {
    let entry: TranscriptEntry?

    init(from decoder: any Decoder) throws {
      entry = try? TranscriptEntry(from: decoder)
    }
  }

  /// Nil when `data` is not a transcript frame at all.
  static func outcome(_ data: Data) -> Outcome? {
    guard data.count <= WireLimits.maxFrameBytes * 2 else { return nil }
    if let page = try? WireCoding.decoder().decode(PageEnvelope.self, from: data).transcriptPage["_0"],
       page.requestId.utf8.count <= 128, page.sessionId.utf8.count <= WireLimits.maxPreviewCharacters
    {
      // Only identify the failed request. A surviving prefix could move the cursor past a gap.
      return .partial(.transcriptPage(TranscriptPage(
        requestId: page.requestId, sessionId: page.sessionId, before: nil, entries: [], hasEarlier: true
      )))
    }
    guard let body = try? WireCoding.decoder().decode(
            Envelope.self,
            from: data
          ).transcript,
          body.sessionId.utf8.count <= WireLimits.maxPreviewCharacters
    else { return nil }
    guard let replace = body.replace, let all = body.entries else { return .damaged(sessionId: body.sessionId) }
    let empty = ServerFrame.transcript(sessionId: body.sessionId, entries: [], replace: replace)
    var remaining = WireLimits.maxFrameBytes - TranscriptFrameBudget.encodedSize(empty)
    var entries: [TranscriptEntry] = []
    for row in all.reversed() {
      guard remaining > 0, let original = row.entry,
            let entry = TranscriptFrameBudget.fitted(original, maxBytes: remaining) else { continue }
      entries.append(entry)
      remaining -= TranscriptFrameBudget.encodedSize(entry) + 1
    }
    guard !entries.isEmpty || all.isEmpty else { return .damaged(sessionId: body.sessionId) }
    return .partial(.transcript(sessionId: body.sessionId, entries: entries.reversed(), replace: replace))
  }
}
