import Foundation
import TamokProtocol

/// Watches status and serves one-shot screen reads and explicitly authorized sends.
actor KeeperSource: SessionSource {
  static let sourceID = "keeper"
  let id = sourceID
  let writeRefusal: String?
  #if canImport(Darwin)
    // Status watch state runs on a dedicated serial queue while kqueue readiness waits suspend off-actor.
    private let queue = DispatchSerialQueue(label: "tamok.keeper.watch", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor {
      queue.asUnownedSerialExecutor()
    }
  #endif

  let recovery: KeeperRecovery?
  let pollTimeoutMilliseconds: Int32
  private var nextRecoveryScan = ContinuousClock.now
  private var origins: [String: String] = [:]
  private var savedRows: [SessionSummary] = []
  let shellStart: KeeperStart?
  let broadcastProcess: @Sendable (Int32, Int32) -> BroadcastProcess?
  let directory: KeeperDirectory
  private(set) var monitor: KeeperMonitor
  private var sessions: [SessionSummary]?
  private var follower: UUID?
  private var screenReads: [String: (id: UUID, task: Task<ScreenSnapshot?, any Error>)] = [:]
  /// What runs in each session, found by a process scan under its keeper (TAM-144); nil leaves rows as reported.
  let identity: KeeperIdentity?
  var identities: [String: KeeperIdentity.Found] = [:]
  private var scannedKeepers: [String: Int32] = [:]
  private var nextIdentityScan = ContinuousClock.now
  var prompts: [String: KeeperScreenPrompt] = [:]
  var spentPrompts: [UUID] = []
  var parsedScreens = ScreenParseCache()
  var nextPromptScan = ContinuousClock.now

  init(
    path: String,
    extraPaths: [String] = [],
    managedSend: Bool = false,
    managedSize: Bool = false,
    keyboard: Bool = false,
    rawKeys: Bool = false,
    recovery: KeeperRecovery? = nil,
    start: KeeperStart? = nil,
    identity: KeeperIdentity? = nil,
    pollTimeoutMilliseconds: Int32 = 250,
    broadcastProcess: @escaping @Sendable (Int32, Int32) -> BroadcastProcess? = BroadcastProcess.foreground
  ) {
    self.pollTimeoutMilliseconds = pollTimeoutMilliseconds
    self.broadcastProcess = broadcastProcess
    let directory = KeeperDirectory(path: path, extraPaths: extraPaths)
    self.identity = identity
    self.recovery = recovery
    shellStart = start
    self.directory = directory
    writeRefusal = managedSend ? nil : "rosta sessions are read-only on this host."
    monitor = KeeperMonitor(
      directory: directory,
      managedSend: managedSend,
      managedSize: managedSize,
      keyboard: keyboard,
      rawKeys: rawKeys
    )
  }

  static func probe(
    path: String,
    extraPaths: [String] = [],
    managedSend: Bool = false,
    managedSize: Bool = false,
    keyboard: Bool = false,
    rawKeys: Bool = false,
    recovery: KeeperRecovery? = nil,
    start: KeeperStart? = nil,
    identity: KeeperIdentity? = nil,
    onActiveChange: (@Sendable (Bool) -> Void)? = nil
  ) -> SourceProbe {
    SourceProbe(
      id: sourceID, name: "rosta",
      isActive: {
        let active = KeeperDirectory(path: path, extraPaths: extraPaths).isAvailable
        onActiveChange?(active)
        return active
      },
      make: { KeeperSource(
        path: path,
        extraPaths: extraPaths,
        managedSend: managedSend,
        managedSize: managedSize,
        keyboard: keyboard,
        rawKeys: rawKeys,
        recovery: recovery,
        start: start,
        identity: identity
      ) }
    )
  }

  func discover() async -> [SessionSummary] {
    let rows: [SessionSummary]
    if let sessions {
      rows = sessions
    } else {
      rows = await pollSessionsAsync()
      sessions = rows
    }
    if !monitor.inventoryComplete {
      DiscoveryCoverage.incomplete()
    }
    await refreshIdentities()
    await refreshScreenPrompts(rows: rows)
    return rows.map { row in
      var enriched = row.withIdentity(identities[row.id])
      if let prompt = prompts[row.id] {
        prompt.apply(to: &enriched, writable: enriched.capabilities.contains(.sendText))
      }
      return enriched
    }
  }

  private func pollSessionsAsync() async -> [SessionSummary] {
    let batch = monitor.preparePoll()
    let ready = await KeeperMonitor.waitForPoll(batch, timeoutMilliseconds: pollTimeoutMilliseconds)
    return monitor.finishPoll(batch, ready: ready)
  }

  /// A new or ended keeper is scanned at once; otherwise at most one scan per refresh interval, because change ticks
  /// can ask for rows more often. The check of a message's recipient needs what runs there now.
  private func refreshIdentities() async {
    guard let identity else { return }
    let keepers = monitor.processRoots().compactMapValues(\.first)
    guard keepers != scannedKeepers || ContinuousClock.now >= nextIdentityScan || FreshIdentities.required
    else { return }
    scannedKeepers = keepers
    nextIdentityScan = .now + .seconds(2)
    identities = await identity.scan(keepers: keepers) { [directory] in directory.liveResume($0) }
  }

  /// The returned ID must already accept a reader subscription when the start result reaches the app.
  func observeStartedShell(_ name: String) throws {
    let deadline = ContinuousClock.now + .seconds(4)
    repeat {
      let rows = monitor.pollSessions()
      if rows.contains(where: { $0.id == name }) {
        sessions = rows
        return
      }
    } while ContinuousClock.now < deadline
    throw WireError(code: .adapterFailed, message: "The new shell could not be observed. Check the session list.")
  }

  nonisolated func changes() -> AsyncStream<Void> {
    AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
      let task = Task { await self.follow(continuation) }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  private func follow(_ continuation: AsyncStream<Void>.Continuation) async {
    let token = UUID()
    follower = token
    while !Task.isCancelled, follower == token {
      var rows = await pollSessionsAsync()
      guard !Task.isCancelled, follower == token else { break }
      if recovery != nil {
        if ContinuousClock.now >= nextRecoveryScan {
          nextRecoveryScan = .now + .seconds(2)
          origins = resumeOrigins(rows)
          savedRows = await scanRecovery()
        }
        rows = recoveredRows(live: rows, saved: savedRows, origins: origins)
      }
      if rows != sessions {
        sessions = rows
        continuation.yield(())
      }
      await Task.yield()
    }
    if follower == token {
      monitor = KeeperMonitor(
        directory: directory,
        managedSend: monitor.managedSend,
        managedSize: monitor.managedSize,
        keyboard: monitor.keyboard,
        rawKeys: monitor.rawKeys
      )
      sessions = nil
      follower = nil
    }
  }

  func processRoots() async -> [String: [Int32]] {
    monitor.processRoots()
  }

  /// The agent's own transcript, when the scan found Claude Code, Codex or Gemini in the session.
  func transcript(sessionID: String, limit: Int) async throws -> [TranscriptEntry] {
    guard let identity, let enrichment = identities[sessionID]?.enrichment else { throw SourceError.notSupported }
    return try await enrichment.transcript(
      limit: limit, claude: identity.claude, codex: identity.codex, gemini: identity.gemini
    )
  }

  func subagentTranscript(sessionID: String, subagentID: String, limit: Int) async throws -> [TranscriptEntry] {
    guard let identity, let enrichment = identities[sessionID]?.enrichment else { throw SourceError.notSupported }
    return try await enrichment.subagentTranscript(
      subagentID, limit: limit, claude: identity.claude, codex: identity.codex
    )
  }

  func screen(sessionID: String) async throws -> ScreenSnapshot? {
    guard let endpoint = monitor.screenEndpoint(for: sessionID) else { throw SourceError.notSupported }
    if let existing = screenReads[sessionID] {
      return try await existing.task.value
    }
    return try await fetchFreshScreen(sessionID: sessionID, endpoint: endpoint)
  }

  /// Captures a guaranteed-fresh screen snapshot on its own one-shot socket connection so pre-write
  /// `TerminalInputCheck` and TOCTOU approval verification never see a pre-paste frame, never return
  /// a spurious `nil`, and can never be starved by continuous background screen polling.
  func freshScreen(sessionID: String) async throws -> ScreenSnapshot? {
    guard let endpoint = monitor.screenEndpoint(for: sessionID) else { throw SourceError.notSupported }
    let directory = directory
    guard let handle = directory.connect(endpoint, name: sessionID, request: .screen) else { return nil }
    defer { try? handle.close() }
    let snapshot = try await KeeperScreen.read(handle, sessionID: sessionID)
    guard monitor.screenEndpoint(for: sessionID) == endpoint else { return nil }
    return snapshot
  }

  func inputScreen(sessionID: String) async throws -> String? {
    try await freshScreen(sessionID: sessionID)?.vt
  }

  private func fetchFreshScreen(
    sessionID: String,
    endpoint: KeeperDirectory.Endpoint
  ) async throws -> ScreenSnapshot? {
    let token = UUID()
    let directory = directory
    let task = Task<ScreenSnapshot?, any Error> {
      guard let handle = directory.connect(endpoint, name: sessionID, request: .screen) else { return nil }
      defer { try? handle.close() }
      return try await KeeperScreen.read(handle, sessionID: sessionID)
    }
    screenReads[sessionID] = (token, task)
    defer {
      if screenReads[sessionID]?.id == token {
        screenReads[sessionID] = nil
      }
    }
    let snapshot = try await task.value
    guard monitor.screenEndpoint(for: sessionID) == endpoint else { return nil }
    return snapshot
  }
}

extension KeeperSource: TerminalBroadcastEvidence {
  func screenAllowsBroadcast(_ id: String) async -> Bool {
    guard let snapshot = try? await screen(sessionID: id) else { return false }
    return TerminalBroadcastWriter.permitsInput(snapshot.vt)
  }

  func sheetRecipient(_ id: String) async -> SheetRecipient? {
    guard let found = identities[id], let row = sessions?.first(where: { $0.id == id }),
          let instance = row.terminalInstance, let pid = found.terminalPID else { return nil }
    if let agent = found.pid, let process = broadcastProcess(agent, pid) {
      return SheetRecipient(nativeID: found.enrichment?.agentSessionID, shell: instance, process: process)
    }
    let match = AgentProcessMatch(shellPid: pid, foregroundPid: found.pid, agent: found.agent)
    return .foreground(match: match, terminal: pid, nativeID: found.enrichment?.agentSessionID, shell: instance)
  }

  func broadcastRecipient(_ id: String) async -> TerminalBroadcastRecipient? {
    guard let found = identities[id], let row = sessions?.first(where: { $0.id == id }),
          row.capabilities.contains([.sendText, .sendKeys]), let instance = row.terminalInstance else { return nil }
    return await .init(
      pid: found.pid,
      terminalPID: found.terminalPID,
      agent: found.agent,
      nativeID: found.enrichment?.agentSessionID,
      instance: instance,
      status: promptStatus(id, instance: instance, agent: found.agent),
      current: broadcastProcess
    )
  }

  private func promptStatus(_ id: String, instance: UUID, agent: AgentKind?) async -> BroadcastStatus? {
    guard var status = monitor.broadcastStatus(id), let agent, status.matches(agent),
          Date().timeIntervalSince(status.at) <= 15, let target = monitor.keyboardTarget(for: id, instance: instance),
          let channel = directory.connect(target.endpoint, name: id, request: .prompt(peer: target.peer)),
          let reply = await KeeperInput.receipt(channel, length: 8),
          reply.starts(with: [1, 0x50, agent == .claude ? 1 : 2, 0])
    else { return nil }
    let revision = reply.suffix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    guard revision != 0 else { return nil }
    status.keeperRevision = revision
    return status
  }
}
