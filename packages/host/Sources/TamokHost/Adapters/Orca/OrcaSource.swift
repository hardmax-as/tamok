#if canImport(AppKit)
  import AppKit
#endif
#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
import Foundation
import TamokProtocol

actor OrcaSource: SessionSource {
  nonisolated let id = "orca"
  static let refusal = "Answer in Orca."
  nonisolated var writeRefusal: String? {
    Self.refusal
  }

  struct Place {
    let workspace: OrcaCLI.Workspace
    let agent: OrcaCLI.Agent
  }

  private let catalog: @Sendable () async -> [RepoEntry]
  private let diagnostic: @Sendable (String) -> Void
  private var lastDiagnostic: String?
  private let cli: OrcaCLI
  private let isRunning: @Sendable () -> Bool
  private let identities: URL
  private let claude: ClaudeCodeEnricher
  private let codex: CodexEnricher
  private var records: [String: Place] = [:]
  private var nextDiscovery = ContinuousClock.now
  private var summaries: [SessionSummary] = []
  private let discoveryInterval: Duration
  private var observedLinks: [OrcaIdentity.Link: String] = [:]

  init(
    runner: any CommandRunner,
    identities: URL,
    claude: ClaudeCodeEnricher,
    codex: CodexEnricher,
    discoveryInterval: Duration = .zero,
    catalog: @escaping @Sendable () async -> [RepoEntry] = { [] },
    diagnostic: @escaping @Sendable (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) },
    isRunning: @escaping @Sendable () -> Bool = { true }
  ) {
    self.catalog = catalog
    self.diagnostic = diagnostic
    cli = OrcaCLI(runner: runner)
    self.isRunning = isRunning
    self.discoveryInterval = discoveryInterval
    self.identities = identities
    self.claude = claude
    self.codex = codex
  }

  static func probe(_ context: TerminalProbeContext, repos: RepoCatalogSource?) -> SourceProbe {
    let installed: @Sendable () -> Bool = { FileManager.default.isExecutableFile(atPath: OrcaCLI.path) }
    let running: @Sendable () -> Bool = {
      #if canImport(AppKit)
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.stablyai.orca").isEmpty
      #else
        false
      #endif
    }
    return SourceProbe(
      id: "orca", name: "Orca",
      isActive: { installed() && running() },
      isInstalled: installed, hint: "Open Orca to see its agents.",
      make: { OrcaSource(
        runner: context.runner,
        identities: OrcaIdentity.database,
        claude: context.claude,
        codex: context.codex,
        discoveryInterval: .seconds(8),
        catalog: { await repos?.latest?.catalog.repos ?? [] },
        isRunning: running
      ) }
    )
  }

  nonisolated func changes() -> AsyncStream<Void> {
    AsyncStream { $0.finish() }
  }

  private func listing() async throws -> [String: Place] {
    guard isRunning() else { return [:] }
    let list = try await cli.read(["worktree", "ps", "--limit", "500"], as: OrcaCLI.Listing.self)
    guard !list.truncated, list.worktrees.count <= 500, list.worktrees.allSatisfy({ $0.agents.count <= 500 }) else {
      throw SourceError.commandFailed("Orca returned a partial local session list.")
    }
    let local = list.worktrees
      .filter { $0.hostId == "local" && $0.path.hasPrefix("/") && $0.path.utf8.count <= 4096 }
    var found: [String: Place] = [:]
    var duplicates = Set<String>()
    for workspace in local {
      for agent in workspace.agents.prefix(500) {
        guard (0 ..< 253_402_300_800_000).contains(agent.updatedAt),
              !agent.paneKey.isEmpty, agent.paneKey.utf8.count <= 512,
              workspace.worktreeId.utf8.count <= 4096, (agent.orcaSessionId?.utf8.count ?? 0) <= 128 else { continue }
        let components = [
          list.installationId.uuidString,
          workspace.worktreeId,
          agent.paneKey,
          agent.orcaSessionId ?? "",
        ]
        let digest = try SHA256.hash(data: JSONEncoder().encode(components)).map { String(format: "%02x", $0) }.joined()
        let key = "orca:" + digest
        let place = Place(workspace: workspace, agent: agent)
        if found.updateValue(place, forKey: key) != nil {
          duplicates.insert(key)
        }
        if found.count > 500 {
          throw SourceError.commandFailed("Orca returned too many agent sessions.")
        }
      }
    }
    for key in duplicates {
      found[key] = nil
    }
    return found
  }

  func discover() async throws -> [SessionSummary] {
    if ContinuousClock.now < nextDiscovery, isRunning() {
      return summaries
    }
    let places: [String: Place]
    do {
      places = try await listing()
      lastDiagnostic = nil
    } catch {
      let message: String = if case let SourceError.commandFailed(reason) = error {
        reason
      } else {
        "Orca session discovery is unavailable."
      }
      return try unavailable(message, error: error)
    }
    let repos = await catalog()
    let links = places.isEmpty ? [:] : OrcaIdentity.links(at: identities)
    observedLinks = links
    records = places
    summaries = places.sorted { $0.key < $1.key }.map { id, place in
      let agent = place.agent
      let provider = agent.agentType ?? "unknown"
      let native = agent.orcaSessionId.flatMap { links[.init(conversation: $0, provider: provider)] }
      var capabilities: SessionCapabilities = []
      if agent.terminal != nil, agent.orcaSessionId != nil {
        capabilities.insert(.readScreen)
      }
      if agent.address?.hasPrefix("orca_session_id:") == true, agent.orcaSessionId != nil {
        capabilities.insert(.readTranscript)
      } else if native.flatMap(UUID.init(uuidString:)) != nil, ["claude", "codex"].contains(provider) {
        capabilities.insert(.readTranscript)
      }
      let title = agent.conversationName ?? agent.displayName ?? place.workspace.displayName
      let path = place.workspace.path
      let repo = repos.first { $0.kind == .git && $0.worktrees?.contains(where: { $0.path == path }) == true }
      let tree = repo?.worktrees?.first { $0.path == path }
      return SessionSummary(
        id: id, title: title.oneLine(limit: WireLimits.maxPreviewCharacters), agent: provider.oneLine(limit: 64),
        agentSessionID: native, source: self.id, cwd: tree?.path, state: agent.sessionState,
        statusSource: .stateFile, updatedAt: Date(timeIntervalSince1970: agent.updatedAt / 1000), repoRoot: repo?.id,
        branch: place.workspace.branch.oneLine(limit: 256),
        preview: agent.lastAssistantMessage?.oneLine(limit: WireLimits.maxPreviewCharacters),
        capabilities: capabilities
      )
    }
    nextDiscovery = .now + discoveryInterval
    return summaries
  }

  private func unavailable(_ message: String, error: any Error) throws -> [SessionSummary] {
    if lastDiagnostic != message {
      diagnostic(message)
    }
    lastDiagnostic = message
    records.removeAll()
    observedLinks.removeAll()
    for index in summaries.indices {
      summaries[index].state = .unknown
      summaries[index].preview = nil
      summaries[index].capabilities = []
      summaries[index].cwd = nil
      summaries[index].repoRoot = nil
    }
    nextDiscovery = .now + discoveryInterval
    guard !summaries.isEmpty else { throw error }
    return summaries
  }

  func verifyHistory(sessionID: String, provider: String, native: String) throws {
    guard let agent = records[sessionID]?.agent, agent.agentType == provider, let id = agent.orcaSessionId else {
      throw SourceError.stalePrompt
    }
    let link = OrcaIdentity.Link(conversation: id, provider: provider)
    guard observedLinks[link] == native, OrcaIdentity.links(at: identities)[link] == native else {
      throw SourceError.stalePrompt
    }
  }

  func transcript(sessionID: String, limit: Int) async throws -> [TranscriptEntry] {
    guard let place = records[sessionID], let orcaID = place.agent.orcaSessionId,
          !orcaID.isEmpty else { throw SourceError.notSupported }
    let provider = place.agent.agentType ?? "unknown"
    let link = OrcaIdentity.Link(conversation: orcaID, provider: provider)
    let native = OrcaIdentity.links(at: identities)[link]
    guard native == observedLinks[link] else { throw SourceError.stalePrompt }
    let entries = try await readHistory(place: place, orcaID: orcaID, native: native, limit: limit)
    guard OrcaIdentity.links(at: identities)[link] == native else { throw SourceError.stalePrompt }
    return entries
  }

  private func readHistory(
    place: Place,
    orcaID: String,
    native: String?,
    limit: Int
  ) async throws -> [TranscriptEntry] {
    let chat = place.agent.address?.hasPrefix("orca_session_id:") == true
    guard let native, UUID(uuidString: native) != nil else {
      guard chat else { throw SourceError.notSupported }
      return try await cli.chat(orcaID, provider: place.agent.agentType, limit: limit)
    }
    switch place.agent.agentType {
    case "claude":
      if let path = await claude.transcriptPath(sessionId: native, cwd: nil) {
        return await claude.transcript(path: path, limit: limit)
      }
    case "codex":
      if let path = await codex.rolloutPath(threadID: native) {
        return await codex.transcript(path: path, limit: limit)
      }
    default: break
    }
    return chat ? try await cli.chat(orcaID, provider: place.agent.agentType, limit: limit) : []
  }

  func screen(sessionID: String) async throws -> ScreenSnapshot? {
    guard let agent = records[sessionID]?.agent else { throw SourceError.unknownSession(sessionID) }
    guard agent.orcaSessionId != nil, let handle = agent.terminal else { throw SourceError.notSupported }
    guard try await listing()[sessionID]?.agent.terminal == handle else { throw SourceError.stalePrompt }
    let result = try await cli.read(["terminal", "read", "--screen", "--terminal", handle], as: OrcaCLI.Screen.self)
      .terminal
    guard result.handle == handle, result.source == "screen", !result.truncated, result.limited != true,
          try await listing()[sessionID]?.agent.terminal == handle else { throw SourceError.stalePrompt }
    let text = TerminalText.screen(Data(result.tail.joined(separator: "\r\n").utf8))
    return ScreenSnapshot(sessionId: sessionID, columns: nil, rows: nil, vt: text, capturedAt: Date())
  }

  func send(text _: String, sessionID _: String) async throws {
    throw SourceError.readOnly(Self.refusal)
  }

  func paste(text _: String, sessionID _: String) async throws {
    throw SourceError.readOnly(Self.refusal)
  }

  func send(key _: TerminalKey, sessionID _: String) async throws {
    throw SourceError.readOnly(Self.refusal)
  }

  func answer(permissionID _: String, decision _: PermissionDecision, sessionID _: String) async throws {
    throw SourceError.readOnly(Self.refusal)
  }
}
