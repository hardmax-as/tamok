import Foundation
import TamokProtocol

/// Subagent transcripts in the store (TAM-47). Untrusted text: capped again here.
public extension HostStore {
  /// The subagent's transcript, or nil until the host has answered a `readSubagent` for it.
  func subagentTranscript(sessionId: String, subagentId: String) -> [TranscriptEntry]? {
    subagentTranscripts[Self.subagentKey(sessionId, subagentId)]
  }

  internal static func subagentKey(_ sessionId: String, _ subagentId: String) -> String {
    sessionId + "\u{1F}" + subagentId
  }

  internal func applySubagentTranscript(_ value: SubagentTranscript) {
    let entries = value.entries.suffix(Self.maxTranscriptEntries).map { entry in
      var copy = entry
      copy.text = WireLimits.truncate(entry.text, to: WireLimits.maxTextCharacters)
      return copy
    }
    subagentTranscripts[Self.subagentKey(value.sessionId, value.subagentId)] = Array(entries)
  }

  /// Drops the transcripts of every session id for which `gone` is true.
  internal func dropSubagentTranscripts(where gone: (String) -> Bool) {
    subagentTranscripts = subagentTranscripts.filter { key, _ in
      !gone(String(key.split(separator: "\u{1F}", maxSplits: 1).first ?? ""))
    }
  }
}

/// The read itself: one request, answered by the transcript and a `writeResult` (or a timeout).
public extension HostConnection {
  func readSubagent(sessionId: String, subagentId: String) async throws(ConnectionError) {
    let id = Self.requestId()
    try await write(.readSubagent(requestId: id, sessionId: sessionId, subagentId: subagentId), id: id, pending: nil)
  }
}
