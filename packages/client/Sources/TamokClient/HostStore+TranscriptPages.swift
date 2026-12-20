import Foundation
import TamokProtocol

/// "Load earlier" in the store (TAM-179): a page goes in front of the entries already held, without duplicates,
/// and only when it continues from the oldest of them. A session with paged history keeps up to
/// `maxPagedTranscriptEntries`, and a later replace keeps the paged entries older than its first entry.
extension HostStore {
  /// The most entries kept for a session whose earlier pages were loaded.
  public static let maxPagedTranscriptEntries = 2000

  func applyTranscriptPage(_ page: TranscriptPage) {
    let existing = transcripts[page.sessionId] ?? []
    // The app moved on (a replace, another page) since the request: the page no longer joins up, so drop it.
    guard page.before == existing.first?.id else {
      transcriptBook.pageArrived(page, hasEarlier: true, added: false)
      return
    }
    let known = Set(existing.map(\.id))
    var seen = Set<String>()
    var incoming = page.entries.filter { !known.contains($0.id) && seen.insert($0.id).inserted }.map { entry in
      var copy = entry
      copy.text = WireLimits.truncate(entry.text, to: WireLimits.maxTextCharacters)
      return copy
    }
    let room = max(0, Self.maxPagedTranscriptEntries - existing.count)
    incoming = Array(incoming.suffix(room))
    transcripts[page.sessionId] = incoming + existing
    // At the app's own cap there is nothing more to load here; the Terminal still has it.
    let more = page.hasEarlier && room > incoming.count
    transcriptBook.pageArrived(page, hasEarlier: more, added: !incoming.isEmpty)
  }

  /// For a replace: the paged entries older than the replace's first entry, or nothing when the replace no longer
  /// meets them (they are dropped and "Load earlier" is offered again).
  func pagedHistory(_ sessionId: String, before firstNew: String?) -> [TranscriptEntry] {
    guard transcriptBook.isPaged(sessionId) else { return [] }
    let existing = transcripts[sessionId] ?? []
    guard let firstNew, let cut = existing.firstIndex(where: { $0.id == firstNew }) else {
      transcriptBook.pagedHistoryDropped(sessionId)
      return []
    }
    return Array(existing[..<cut])
  }

  func loadingEarlier(_ sessionId: String) {
    transcriptBook.loadingEarlier(sessionId)
  }

  func earlierFailed(_ sessionId: String, message: String) {
    transcriptBook.earlierFailed(sessionId, message: message)
  }

  public func earlierTranscript(for sessionId: String) -> TranscriptBook.Earlier {
    transcriptBook.earlier(for: sessionId)
  }
}
