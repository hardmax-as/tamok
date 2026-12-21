import Foundation
import TamokProtocol

extension ZmxParsers {
  /// Parses `zmx ls` while returning session names that reported an inline `err=…` status.
  static func listWithErrors(_ output: String) -> (entries: [ZmxSessionEntry], erroredNames: Set<String>) {
    var result: [ZmxSessionEntry] = []
    var errored: Set<String> = []
    for rawLine in output.split(separator: "\n") {
      var line = rawLine.trimmingCharacters(in: .whitespaces)
      let isCurrent = line.hasPrefix("→")
      if isCurrent {
        line = line.dropFirst().trimmingCharacters(in: .whitespaces)
      }
      var fields: [String: String] = [:]
      var labels: [String: String] = [:]
      for part in line.split(separator: "\t") {
        guard let equals = part.firstIndex(of: "=") else { continue }
        let key = String(part[..<equals])
        let value = String(part[part.index(after: equals)...])
        if knownKeys.contains(key) || key == "err" || key == "status" {
          fields[key] = value
        } else {
          labels[key] = value
        }
      }
      if fields["err"] != nil {
        DiscoveryCoverage.incomplete()
        if let name = fields["name"], isAddressable(name) {
          errored.insert(name)
        }
        continue
      }
      guard let name = fields["name"], let pid = fields["pid"].flatMap({ Int32($0) }) else {
        DiscoveryCoverage.incomplete()
        continue
      }
      result.append(ZmxSessionEntry(
        name: name,
        pid: pid,
        clients: fields["clients"].flatMap { Int($0) } ?? 0,
        created: fields["created"].flatMap { TimeInterval($0) }.map { Date(timeIntervalSince1970: $0) },
        cwd: fields["cwd"],
        command: fields["cmd"],
        labels: labels,
        isCurrent: isCurrent
      ))
    }
    return (result, errored)
  }
}

extension ZmxSource {
  struct ResolveContext {
    let previous: Record?
    let verified: UUID?
    let hasPrompt: Bool
    let now: Date
  }

  /// Builds one discovered record while shielding live agents from transient `ps`/`lsof`/`lstart` timeouts
  /// (`TAM-273`). Carried-over records stay read-only (`allowsInput = false`) and expire after `graceWindow`.
  func resolveRecord(
    entry: ZmxSessionEntry,
    match: AgentProcessMatch,
    scan: TerminalAgentScan.Result,
    context: ResolveContext
  ) -> Record? {
    let previous = context.previous
    let verified = context.verified
    let now = context.now
    let sameTerminal = previous?.entry.pid == entry.pid && previous?.entry.created == entry.created
    if let previous, sameTerminal,
       TerminalScanContinuity.shouldCarry(
         isComplete: scan.table.isComplete,
         previousHadAgent: previous.match.agent != nil,
         degradedSince: previous.degradedSince,
         now: now,
         window: configuration.graceWindow
       )
    {
      var carried = previous
      carried.entry = entry
      carried.writable = verified != nil
      carried.allowsInput = false
      carried.degradedSince = previous.degradedSince ?? now
      return carried
    }

    if match.agent == nil, !configuration.includeShellSessions, !context.hasPrompt {
      return nil
    }

    var record = Record(
      entry: entry,
      match: match,
      scan: scan,
      previous: previous,
      verified: verified,
      processFacts: configuration.processFacts
    )
    if match.agent == nil, context.hasPrompt {
      record.allowsInput = false
    }
    record.cwd = scan.cwd(match) ?? record.enrichment?.cwd ?? entry.cwd
    if let previous, sameTerminal,
       shouldCarryAuxiliaryEnrichment(fresh: record, previous: previous, scan: scan, now: now)
    {
      record.enrichment = previous.enrichment
      record.codexProcess = previous.codexProcess
      record.geminiProcess = previous.geminiProcess
      record.geminiKernelFacts = previous.geminiKernelFacts
      record.cwd = record.cwd ?? previous.cwd
      record.conversationScope = record.conversationScope ?? previous.conversationScope
      record.allowsInput = false
      record.degradedSince = previous.degradedSince ?? now
    }
    return record
  }

  private func shouldCarryAuxiliaryEnrichment(
    fresh: Record,
    previous: Record,
    scan: TerminalAgentScan.Result,
    now: Date
  ) -> Bool {
    guard scan.table.isComplete,
          let agent = fresh.match.agent,
          previous.match.agent == agent,
          previous.match.agentPid == fresh.match.agentPid,
          TerminalScanContinuity.isWithinGrace(
            since: previous.degradedSince, now: now, window: configuration.graceWindow
          )
    else { return false }
    switch agent {
    case .gemini:
      let auxiliaryIncomplete = !scan.cwdsComplete || !scan.startTimesComplete || !scan.geminiOpenIDsComplete
      let lostBinding = fresh.geminiProcess == nil || fresh.enrichment?.agentSessionID == nil
      return auxiliaryIncomplete && lostBinding && previous.enrichment?.agentSessionID != nil
    case .codex:
      let auxiliaryIncomplete = !scan.cwdsComplete || !scan.startTimesComplete || !scan.codexWritersComplete
      let lostBinding = fresh.codexProcess == nil || fresh.enrichment?.agentSessionID == nil
      return auxiliaryIncomplete && lostBinding && previous.enrichment?.agentSessionID != nil
    case .claude:
      return !scan.cwdsComplete && fresh.cwd == nil && previous.cwd != nil
    case .opencode, .pi, .kimi:
      return false
    }
  }
}
