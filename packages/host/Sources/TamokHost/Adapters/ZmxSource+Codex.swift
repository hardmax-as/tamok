import Foundation
import TamokProtocol

extension ZmxSource {
  struct Record: Sendable {
    /// The verified process identity, or a read-only ID while the process cannot be verified.
    let instance: UUID
    var writable: Bool
    var entry: ZmxSessionEntry
    var match: AgentProcessMatch
    var enrichment: AgentEnrichment?
    var codexProcess: CodexProcess?
    var geminiProcess: GeminiProcess?
    var geminiKernelFacts: KernelProcess.Facts?
    var conversationScope: UUID?
    var allowsInput = true
    /// When transient scan degradation began carrying this record forward read-only (`TAM-273`).
    var degradedSince: Date?
    /// Screen-parsed queued footer state for `agy` sessions (`TAM-274`).
    var queueTurn: UUID?
    var queueFirstSeen: Date?
    var queueEntries: [TranscriptEntry] = []
    var queueReview: QueueReview?
    /// The session's zmx daemon, the parent of the process zmx started; nil when the table shows no such parent.
    var daemon: Int32?
    /// The working directory the inbox shows: the agent's live one, else the one zmx started the session in.
    var cwd: String?

    var sessionID: String {
      let terminal = "zmx:\(entry.name)~\(instance.uuidString)"
      // A stale Chat request can arrive after rediscovery has already installed another thread.
      if let port = enrichment?.codexTUIPort, let thread = enrichment?.agentSessionID {
        return terminal + "~\(thread)~\(port)"
      }
      if match.agent == .gemini, let conversation = enrichment?.agentSessionID {
        return terminal + "~\(conversation)"
      }
      return terminal
    }

    init(
      entry: ZmxSessionEntry, match: AgentProcessMatch, scan: TerminalAgentScan.Result, previous: Record?,
      verified: UUID?, processFacts: (Int32) -> KernelProcess.Facts? = KernelProcess.facts
    ) {
      self.entry = entry
      self.match = match
      enrichment = scan.enrichment(match)
      codexProcess = match.agentPid.flatMap { scan.codexProcesses[$0] }
      geminiProcess = match.agentPid.flatMap { scan.geminiProcesses[$0] }
      geminiKernelFacts = match.agent == .gemini ? match.agentPid.flatMap(processFacts) : nil
      let sameTerminal = previous?.entry.pid == entry.pid && previous?.entry.created == entry.created
      let readID = sameTerminal ? previous?.instance : nil
      instance = verified ?? readID ?? UUID()
      writable = verified != nil
      daemon = scan.table.entries[entry.pid].flatMap { scan.table.entries[$0.ppid] }
        .flatMap { ZmxSource.isDaemon($0.command) ? $0.pid : nil }
      let unknownCodexJob = match.foregroundPid == nil && scan.table.children(of: match.shellPid)
        .contains { AgentProcessFinder.agent(of: $0.command) == .codex }
      let unknownGeminiJob = match.foregroundPid == nil && scan.table.children(of: match.shellPid)
        .contains { AgentProcessFinder.agent(of: $0.command) == .gemini }
      let unresolved = match.agent == .codex && enrichment?.agentSessionID == nil
      let missingGemini = match.agent == .gemini && (geminiProcess == nil || geminiKernelFacts == nil)
      allowsInput = scan.table.entries[entry.pid] != nil && !unknownCodexJob && !unknownGeminiJob
        && !unresolved && !missingGemini
      guard unresolved || unknownCodexJob else { return }
      if sameTerminal, previous?.match == match, previous?.codexProcess == codexProcess,
         let old = previous?.conversationScope
      {
        conversationScope = old
      } else {
        conversationScope = UUID()
      }
    }
  }

  public func discover() async throws -> [SessionSummary] {
    try await discoverWithHookThreads().sessions
  }

  /// Recheck all terminal clients together so same-directory siblings still participate in matching.
  func validateCodex(_ record: Record) async throws {
    var mode = CodexDiscoveryMode.verifyTerminalIdentity
    if let port = record.enrichment?.codexTUIPort {
      guard let process = record.codexProcess, let thread = record.enrichment?.agentSessionID,
            let path = record.enrichment?.transcriptPath else { throw SourceError.stalePrompt }
      mode = .verifyTUI(.init(process: process, thread: thread, port: port, path: path))
    }
    let (listing, scan) = try await scanTerminals(mode: mode)
    let entries = listing.entries
    guard let process = record.codexProcess,
          let index = entries.firstIndex(where: { $0.socketKey == record.entry.socketKey }),
          entries[index].pid == record.entry.pid, entries[index].created == record.entry.created,
          scan.matches[index] == record.match, scan.codexProcesses[process.pid] == process,
          let found = scan.enrichment(scan.matches[index]), found.agentSessionID == record.enrichment?.agentSessionID,
          found.codexTUIPort == record.enrichment?.codexTUIPort
    else { throw SourceError.stalePrompt }
  }

  func writableRecord(for sessionID: String) async throws -> Record {
    let record = try await record(for: sessionID)
    guard record.allowsInput else { throw SourceError.readOnly("The terminal agent could not be verified.") }
    if record.match.agent == .codex {
      try await validateCodex(record)
    } else if record.match.agent == .gemini {
      try await validateGemini(record)
    }
    return record
  }

  func readConversation(_ read: CodexConversationRead, limit: Int) async throws -> CodexConversationPage {
    let record = try await record(for: read.sessionId)
    guard record.conversationScope == read.scope, record.entry.created != nil,
          let process = record.codexProcess else { throw SourceError.stalePrompt }
    let page = try await codex.conversationPage(read, cwd: process.cwd, limit: limit)
    try await validateCodex(record)
    guard try await self.record(for: read.sessionId).conversationScope == read.scope
    else { throw SourceError.stalePrompt }
    return page
  }
}
