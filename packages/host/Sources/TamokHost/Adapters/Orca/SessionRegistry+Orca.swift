import TamokProtocol

extension SessionRegistry {
  /// Orca has a separate conversation ID. When a provider source is present, route only the
  /// transcript through it. All status and controls on the Orca row still belong to Orca.
  func joinOrcaHistory(into rows: inout [String: SessionSummary]) {
    guard let places = discovered["orca"], !places.isEmpty else { return }
    let providers = ["claude", "codex", "opencode"]
    let history = Dictionary(grouping: providers.flatMap { discovered[$0] ?? [] }.filter {
      $0.source == $0.agent && $0.capabilities.contains(.readTranscript)
    }, by: { OrcaIdentity.Link(conversation: $0.agentSessionID ?? "", provider: $0.agent) })
    for var row in places where row.state != .unknown || !row.capabilities.isEmpty {
      guard routes[row.id]?.source is OrcaSource, let native = row.agentSessionID, !native.isEmpty,
            let candidates = history[.init(conversation: native, provider: row.agent)], candidates.count == 1,
            let source = candidates.first, let route = routes[source.id] else { continue }
      transcriptRoutes[row.id] = route
      row.capabilities.insert(.readTranscript)
      rows[row.id] = row
    }
  }

  func syncOrcaImageOwners(_ rows: [String: SessionSummary]) {
    var owners: [String: TranscriptImages.Owner] = [:]
    for row in rows.values where row.source == "orca" && row.capabilities.contains(.readTranscript) {
      guard let terminal = routes[row.id], let orca = terminal.source as? OrcaSource,
            let native = row.agentSessionID else { continue }
      let history = transcriptRoutes[row.id] ?? terminal
      owners[row.id] = .init(
        adapter: ObjectIdentifier(orca),
        provider: row.agent,
        native: native,
        historySource: history.source.id,
        historyID: history.rawID
      )
    }
    transcriptImages.sync(owners)
  }

  private func verify(
    _ lease: TranscriptImages.Lease, sessionID: String, terminal: Route, orca: OrcaSource
  ) async throws {
    do {
      try await orca.verifyHistory(
        sessionID: terminal.rawID, provider: lease.owner.provider, native: lease.owner.native
      )
      guard transcriptImages.lease(for: sessionID) == lease else { throw SourceError.stalePrompt }
    } catch {
      transcriptImages.revoke(lease, for: sessionID)
      throw error
    }
  }

  func orcaTranscript(
    _ id: String, terminal: Route, history: Route, orca: OrcaSource, limit: Int
  ) async throws -> [TranscriptEntry] {
    guard let lease = transcriptImages.lease(for: id) else {
      guard history.source.id == orca.id else { throw SourceError.stalePrompt }
      // Orca's structured chat can be readable before a provider link exists.
      return try await TranscriptImages.$store.withValue(nil) {
        try await orca.transcript(sessionID: terminal.rawID, limit: limit)
      }
    }
    try await verify(lease, sessionID: id, terminal: terminal, orca: orca)
    do {
      let entries = try await TranscriptImages.$store.withValue(transcriptImages.writer(for: id, lease: lease)) {
        try await history.source.transcript(sessionID: history.rawID, limit: limit)
      }
      try await verify(lease, sessionID: id, terminal: terminal, orca: orca)
      return entries
    } catch SourceError.stalePrompt {
      transcriptImages.revoke(lease, for: id)
      throw SourceError.stalePrompt
    }
  }

  func transcriptImage(_ request: FileReadRequest, sessionID: String) async throws -> FilePreviewReader.Chunk {
    guard let row = merged[sessionID] else { throw WireError(preview: .notFound) }
    guard row.source == "orca" else { return try transcriptImages.read(request, sessionID: sessionID) }
    guard let terminal = routes[sessionID], let orca = terminal.source as? OrcaSource,
          let lease = transcriptImages.lease(for: sessionID) else { throw WireError(preview: .notFound) }
    do {
      try await verify(lease, sessionID: sessionID, terminal: terminal, orca: orca)
    } catch { throw WireError(preview: .notFound) }
    return try transcriptImages.read(request, sessionID: sessionID, lease: lease)
  }
}
