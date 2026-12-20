import Foundation
import TamokProtocol

extension ZmxSource {
  /// Re-verifies that the exact interactive `agy` process (PID, start time, kernel identity and bound
  /// conversation) is still the foreground job in this zmx terminal before delivering any input.
  func validateGemini(_ record: Record) async throws {
    guard let process = record.geminiProcess, let expectedFacts = record.geminiKernelFacts else {
      throw SourceError.stalePrompt
    }
    let (listing, scan) = try await scanTerminals(mode: .verifyTerminalIdentity)
    let entries = listing.entries
    guard let index = entries.firstIndex(where: { $0.socketKey == record.entry.socketKey }),
          entries[index].pid == record.entry.pid,
          entries[index].created == record.entry.created,
          scan.matches[index] == record.match,
          scan.geminiProcesses[process.pid] == process,
          let pid = record.match.agentPid,
          let command = scan.table.entries[pid]?.command,
          GeminiParsers.isInteractive(command),
          scan.enrichment(scan.matches[index])?.agentSessionID == record.enrichment?.agentSessionID,
          configuration.processFacts(pid) == expectedFacts
    else { throw SourceError.stalePrompt }
  }
}
