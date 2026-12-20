import Foundation
import TamokProtocol

/// "Load earlier" on the demo host (TAM-179). `-TamokDemoLongTranscript <session>` gives one chat a long history:
/// the subscription sends its newest `liveWindow` entries, and each page the `liveWindow` before the oldest held.
extension DemoHost {
  static let liveWindow = 40

  static func withTranscriptPages(_ session: SessionSummary) -> SessionSummary {
    var session = session
    if session.capabilities.contains(.readTranscript) {
      session.capabilities.insert(.readTranscriptPages)
    }
    return session
  }

  /// Puts `count` older notes in front of the session's transcript.
  public func makeLongTranscript(_ sessionId: String, count: Int = 150) {
    let start = Date(timeIntervalSince1970: 1_795_700_000)
    let notes = (0 ..< count).map { index in
      TranscriptEntry(
        id: "earlier-\(index)", role: index.isMultiple(of: 2) ? .user : .assistant, text: "Earlier note \(index)",
        timestamp: start.addingTimeInterval(Double(index) * 60)
      )
    }
    transcripts[sessionId] = notes + (transcripts[sessionId] ?? [])
    longTranscripts.insert(sessionId)
  }

  func handleTranscriptPage(requestId: String, sessionId: String, before: String?) async {
    guard sessions[sessionId] != nil else {
      return await emit(.writeResult(requestId: requestId, error: WireError(code: .unknownSession, message: "gone")))
    }
    let all = transcripts[sessionId] ?? []
    let end = before.flatMap { id in all.firstIndex { $0.id == id } } ?? (before == nil ? all.count : nil)
    guard let end else {
      let error = WireError(code: .notSupported, message: "Those messages are no longer in this conversation.")
      return await emit(.writeResult(requestId: requestId, error: error))
    }
    let start = max(0, end - Self.liveWindow)
    await emit(.transcriptPage(TranscriptPage(
      requestId: requestId, sessionId: sessionId, before: before, entries: Array(all[start ..< end]),
      hasEarlier: start > 0
    )))
    await emit(.writeResult(requestId: requestId, error: nil))
  }
}
