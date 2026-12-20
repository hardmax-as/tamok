import Foundation
import TamokProtocol

/// Sources that come and go while the host runs (TAM-46: tmux started after the host, herdr quit), and the
/// route from a wire session id to its source.
public extension SessionRegistry {
  /// The ids of the registered sources, in registration order.
  var sourceIDs: [String] {
    sources.map(\.id)
  }

  internal func refreshAll() async {
    for id in sourceIDs {
      if let current = sources.first(where: { $0.id == id }) {
        await load(current)
      }
    }
    await recompute()
  }

  /// Adds (or replaces) a source while running and discovers it at once.
  func add(_ source: any SessionSource) async {
    changeTasks.removeValue(forKey: source.id)?.cancel()
    register(source)
    if started {
      await refresh(sourceID: source.id)
    }
  }

  /// Removes a source and its sessions (clients get `sessionRemoved`).
  func remove(sourceID: String) async {
    guard sources.contains(where: { $0.id == sourceID }) else { return }
    sources.removeAll { $0.id == sourceID }
    // An inventory taken before this loss cannot account for the missing source. Invalidate in-flight scans too.
    missingResumeSources.insert(sourceID)
    inventories.removeAll()
    loads[sourceID] = nil
    for source in sources {
      loads[source.id] = SourceLoadState()
    }
    changeTasks.removeValue(forKey: sourceID)?.cancel()
    for session in discovered.removeValue(forKey: sourceID) ?? [] {
      terminalRecipients[session.id] = nil
      sheetOffers[session.id] = nil
      routes.removeValue(forKey: session.id)
    }
    await recompute()
  }

  internal func followChanges(of source: any SessionSource) {
    let id = source.id
    let changes = source.changes()
    changeTasks[id]?.cancel()
    changeTasks[id] = Task { [weak self] in
      for await _ in changes {
        await self?.refresh(sourceID: id)
      }
    }
  }

  /// The source and raw id for `sessionID`, when the session has `capability`. A write to a session whose
  /// source can never write fails with that source's reason (`SourceError.readOnly`).
  internal func route(for sessionID: String, needs capability: SessionCapabilities) throws -> Route {
    guard let session = merged[sessionID] else { throw SourceError.unknownSession(sessionID) }
    guard let route = routes[sessionID] else { throw SourceError.notSupported }
    guard session.capabilities.contains(capability) else {
      let writes: SessionCapabilities = [.sendText, .sendKeys]
      if !capability.isDisjoint(with: writes), let reason = route.source.writeRefusal {
        throw SourceError.readOnly(reason)
      }
      throw SourceError.notSupported
    }
    return route
  }
}

extension SessionRegistry {
  func discoveredRowsWithHistory() -> [String: SessionSummary] {
    var rows: [String: SessionSummary] = [:]
    for list in discovered.values {
      for session in list {
        rows[session.id] = session
      }
    }

    joinPiHistory(into: &rows)
    joinOrcaHistory(into: &rows)
    reconcilePlainTerminals(in: &rows)
    reconcileParadev(in: &rows)
    return rows
  }

  /// Drops a read-only `terminal` fallback row whenever a live terminal multiplexer (`keeper`, `zmx`, `tmux`,
  /// `herdr`, `zellij`, `wezterm`, `kitty`, `cmux`, `rex`) already owns the exact same `(agent, agentSessionID)`.
  /// Keeps inbox rows deduplicated and prevents duplicate native IDs from blocking hook/permission routing.
  func reconcilePlainTerminals(in rows: inout [String: SessionSummary]) {
    let terminalRows = rows.values
      .filter { $0.source == "terminal" }
      .sorted { $0.id < $1.id }
    guard !terminalRows.isEmpty else { return }

    let ownedSources: Set = [
      "keeper", "zmx", "herdr", "tmux", "zellij", "wezterm", "kitty", "cmux", "rex",
    ]
    var ownedIdentities: Set<String> = []
    for row in rows.values where ownedSources.contains(row.source) {
      if let nativeID = row.agentSessionID, !nativeID.isEmpty {
        ownedIdentities.insert("\(row.agent)\0\(nativeID)")
      }
    }
    guard !ownedIdentities.isEmpty else { return }

    for row in terminalRows {
      guard let nativeID = row.agentSessionID, !nativeID.isEmpty else { continue }
      if ownedIdentities.contains("\(row.agent)\0\(nativeID)") {
        rows.removeValue(forKey: row.id)
      }
    }
  }

  struct SourceLoadState {
    var epoch = UUID()
    var startedSeq: UInt64 = 0
    var storedSeq: UInt64 = 0
  }

  struct Route {
    let source: any SessionSource
    let rawID: String
    var codexHookThreadID: String?
    var sheetRecipient: SheetRecipient?
  }

  @discardableResult
  func load(_ source: any SessionSource) async -> Bool {
    guard sources.contains(where: { $0.id == source.id }), var state = loads[source.id] else { return false }
    state.startedSeq += 1
    let epoch = state.epoch
    let seq = state.startedSeq
    loads[source.id] = state
    let coverage = DiscoveryCoverage()
    guard let (list, hookThreads) = try? await DiscoveryCoverage.$current.withValue(coverage, operation: {
      try await source.discoverForRegistry()
    }) else {
      if var current = loads[source.id], current.epoch == epoch, seq == current.startedSeq, seq > current.storedSeq {
        current.storedSeq = seq
        loads[source.id] = current
        for row in discovered[source.id] ?? [] {
          terminalRecipients[row.id] = nil
          routes[row.id]?.sheetRecipient = nil
          sheetOffers[row.id] = nil
        }
        inventories[source.id] = nil
      }
      return false
    }
    var keyboards: [String: SheetRecipient] = [:]
    if let keyboard = source as? any TerminalSheetSource {
      for row in list.prefix(500) where row.acceptsSheetInput {
        keyboards[row.id] = await keyboard.sheetRecipient(row.id)
      }
    }
    let recipients: [String: TerminalBroadcastRecipient] = if let terminal = source as? any TerminalBroadcastSource {
      await broadcastRecipients(in: list, from: terminal)
    } else {
      [:]
    }
    guard var current = loads[source.id], current.epoch == epoch, seq > current.storedSeq else { return false }
    current.storedSeq = seq
    loads[source.id] = current
    store(list, from: source, hookThreads: hookThreads, recipients: recipients, keyboards: keyboards)
    inventories[source.id] = list.count <= 500 ? coverage.inventory : nil
    return true
  }

  private func store(
    _ list: [SessionSummary],
    from source: any SessionSource,
    hookThreads: [String: String],
    recipients: [String: TerminalBroadcastRecipient], keyboards: [String: SheetRecipient]
  ) {
    let prefix = source.id + ":"
    var summaries: [SessionSummary] = []
    for (index, var session) in list.enumerated() where index < 500 {
      let rawID = session.id
      let wireID = rawID.hasPrefix(prefix) ? rawID : prefix + rawID
      terminalRecipients[wireID] = recipients[rawID]
      routes[wireID] = Route(
        source: source,
        rawID: rawID,
        codexHookThreadID: hookThreads[rawID],
        sheetRecipient: keyboards[rawID]
      )
      session.id = wireID
      if let nativeID = session.agentSessionID, nativeID.isEmpty || nativeID.count > HookLimits.maxIDCharacters {
        session.agentSessionID = nil
      }
      if session.source.isEmpty {
        session.source = source.id
      }
      session.title = WireLimits.truncate(session.title, to: WireLimits.maxPreviewCharacters)
      session.preview = session.preview.map { WireLimits.truncate($0, to: WireLimits.maxPreviewCharacters) }
      if let line = session.inboxRow?.activityLine {
        session.inboxRow?.activityLine = ActivityLine.cap(line)
      }
      if session.broadcastState == nil {
        session.broadcastRevision = nil
      }
      session.repositoryAttachmentTarget = Self.repositoryAttachmentTarget(for: session)
      session.capabilities.remove(.storeAttachmentInRepository)
      summaries.append(session)
    }
    let previous = Set((discovered[source.id] ?? []).map(\.id))
    for gone in previous.subtracting(summaries.map(\.id)) {
      terminalRecipients[gone] = nil
      routes.removeValue(forKey: gone)
    }
    discovered[source.id] = summaries
  }

  private func broadcastRecipients(in list: [SessionSummary], from terminal: any TerminalBroadcastSource) async
    -> [String: TerminalBroadcastRecipient]
  {
    var recipients: [String: TerminalBroadcastRecipient] = [:]
    for row in list.prefix(500) where row.pendingPermission == nil && row.capabilities.contains(.sendText)
      && row.agentSessionID != nil
    {
      if case .needsYou = row.state {
        continue
      }
      if row.statusSource == .programStatus, ![.idle, .done, .unknown].contains(row.state) {
        continue
      }
      if let recipient = await terminal.broadcastRecipient(row.id), await terminal.screenAllowsBroadcast(row.id),
         await terminal.broadcastWriter(row.id, for: recipient) != nil
      {
        recipients[row.id] = recipient
      }
    }
    return recipients
  }

  /// A terminal owns its row and actions. An exact native identity can supply its transcript from disk.
  func joinPiHistory(into rows: inout [String: SessionSummary]) {
    transcriptRoutes.removeAll(keepingCapacity: true)
    let history = Dictionary(grouping: discovered["pi"] ?? [], by: \.agentSessionID)
    let live = rows.values.filter { $0.source != "pi" && $0.agent.lowercased() == "pi" }
    // A generic blocked terminal (heuristic/unverified) has no evidence of an outstanding Pi UI prompt.
    // Verified Pi signals — native OSC 7501 (`programStatus`) and the Pi status extension (`hook`) — stay intact.
    for var pane in live {
      if case .needsYou = pane.state, pane.pendingPermission == nil,
         pane.statusSource != .programStatus, pane.statusSource != .hook
      {
        pane.state = .unknown
        rows[pane.id] = pane
      }
    }
    for (nativeID, panes) in Dictionary(grouping: live, by: \.agentSessionID) {
      guard let nativeID, panes.count == 1, let pane = panes.first, var terminal = rows[pane.id],
            let candidates = history[nativeID] else { continue }
      // Two files can share an ID. That makes the transcript ambiguous even when the live owner is unique.
      let reports = candidates.filter { $0.statusSource == .hook }
      if reports.count == 1, let report = reports.first {
        terminal.state = report.state
        terminal.statusSource = .hook
        terminal.updatedAt = report.updatedAt
        rows.removeValue(forKey: report.id)
      }
      let archives = candidates.filter { $0.capabilities.contains(.readTranscript) }
      if archives.count == 1, let saved = archives.first, let historyRoute = routes[saved.id] {
        rows.removeValue(forKey: saved.id)
        if !terminal.capabilities.contains(.readTranscript) {
          transcriptRoutes[terminal.id] = historyRoute
          terminal.capabilities.insert(.readTranscript)
        }
      }
      rows[terminal.id] = terminal
    }
  }
}

extension SessionSource {
  /// Keep the inbox identities and rows from a single discovery pass.
  func discoverForRegistry() async throws -> (sessions: [SessionSummary], hookThreads: [String: String]) {
    if let zmx = self as? ZmxSource {
      return try await zmx.discoverWithHookThreads()
    }
    return try await (discover(), [:])
  }
}
