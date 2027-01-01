import Foundation
import Synchronization
import TamokProtocol

/// A status signal from an agent hook, keyed by the agent's own session id.
public struct HookSignal: Equatable, Sendable {
  public var agentSessionID: String
  public var agent: AgentKind
  public var zmxSession: String?
  public var cwd: String?
  public var state: SessionState
  public var at: Date
  /// A timed-out callback can leave a shorter rendering of the same request on screen.
  var expiredApproval = false
  public var atInputPrompt: Bool
  public var activity: HookActivity

  public init(
    agentSessionID: String,
    agent: AgentKind = .claude,
    zmxSession: String? = nil,
    cwd: String? = nil,
    state: SessionState,
    at: Date,
    atInputPrompt: Bool = false,
    activity: HookActivity = .keep
  ) {
    self.agent = agent
    self.agentSessionID = agentSessionID
    self.zmxSession = zmxSession
    self.cwd = cwd
    self.state = state
    self.at = at
    self.atInputPrompt = atInputPrompt
    self.activity = activity
  }
}

/// What `SessionRegistry.connect` hands a new client.
public struct Subscription: Sendable {
  public let initial: [ServerFrame]
  public let stream: AsyncStream<ServerFrame>
  public let id: UUID
}

/// Where a permission answer must go.
public enum PermissionOwner: Sendable {
  case broker
  case source(any SessionSource, rawID: String)
  case stale
  case unknownSession
}

/// Holds the sources, merges their sessions with hook signals and held permissions, numbers every change
/// with a monotonic seq, keeps a ring buffer of deltas for resume, and fans changes out to subscribers.
///
/// Session ids on the wire are `<source id>:<source's own id>`. The registry keeps the mapping back, so
/// sources always receive the id they reported.
public actor SessionRegistry {
  let transcriptReads = TranscriptReads()
  /// A fallback must not approve a shorter rendering of the hook it just replaced.
  var unverifiedScreen: [String: String] = [:]
  /// Source id used for sessions that exist only because a hook reported them.
  public static let hookSourceID = "hook"
  static let hookSessionLifetime: TimeInterval = 6 * 60 * 60

  nonisolated let transcriptImages = TranscriptImages()
  var sources: [any SessionSource] = []
  var discovered: [String: [SessionSummary]] = [:]
  var transcriptRoutes: [String: Route] = [:]
  var routes: [String: Route] = [:]
  /// Last confirmed native permission wait for each discovered terminal. Used only to refuse input.
  private var permissionWaitKeys: [String: String] = [:]
  private var hookRevisions: [String: UUID] = [:]
  var signals: [String: HookSignal] = [:]
  /// The latest PreToolUse line per agent session id, until a turn boundary clears it.
  var hookActivities: [String: String] = [:]
  /// Streaming reply text from `MessageDisplay` hooks (TAM-44), by agent session id.
  var streamingReplies = StreamingReplyStore()
  /// Subagents at work per agent session id, from hooks (SessionRegistry+ActiveSubagents.swift).
  var activeSubagents = ActiveSubagents()
  /// Which agent session id each wire session's hooks came from, as matched in the last `recompute`.
  var hookKeys: [String: String] = [:]
  /// PR badges for inbox rows (TAM-32); nil = none.
  private(set) var pullRequestProvider: PullRequestProvider?
  var merged: [String: SessionSummary] = [:]
  var resumeClaims: [ResumeConversation: ResumeClaim] = [:]
  var launchingResumes: Set<UUID> = []
  var loadedResumeClaims = false
  let resumeClaimFile: URL?
  // The terminal owner checks this under the same lock as its final synchronous peer write.
  nonisolated let unpromptedSessions = Mutex<Set<String>>([])
  var terminalRecipients: [String: TerminalBroadcastRecipient] = [:]
  var consumedBroadcasts: [String: UUID] = [:]
  var sendingBroadcasts: Set<String> = []
  var loads: [String: SourceLoadState] = [:]
  var missingResumeSources: Set<String> = []
  var inventories: [String: DiscoveryCoverage.Inventory] = [:]
  var sheetOffers: [String: SheetOffer] = [:]
  var broadcastOffers: [String: BroadcastOffer] = [:]
  var modelBusy: Set<String> = []
  var modelPending: [String: PendingModelSwitch] = [:]
  var modelConfirmed: [String: SessionModel] = [:]
  /// Each row's state as its source reported it in the last `recompute`, before hook signals.
  var modelSourceStates: [String: SessionState] = [:]
  /// Switches kept for the end of the turn (SessionRegistry+ModelSchedule.swift), and their outcome for a while.
  var modelSchedules = ModelSchedules()
  var claudeStartModels: [String: SessionModel] = [:]
  var launchModels: [String: LaunchedSessionModel] = [:]
  private var log: DeltaLog
  private var subscribers: [UUID: AsyncStream<ServerFrame>.Continuation] = [:]
  private var tasks: [Task<Void, Never>] = []
  /// One `changes()` follower per source id, so sources can come and go while running.
  var changeTasks: [String: Task<Void, Never>] = [:]
  var started = false
  private let broker: PermissionBroker?
  private let refreshInterval: Duration
  let now: @Sendable () -> Date
  /// Parked and snoozed sessions (TAM-138, SessionRegistry+Parking.swift), kept in `parkingFile` when set.
  var parked: [String: ParkedSession]
  var parkedMissingSince: [String: Date] = [:]
  let parkingFile: ParkingFile?
  /// User-chosen session titles (`SessionRegistry+Rename.swift`), kept in `titlesFile` when set.
  var customTitles: [String: String]
  var customTitlesMissingSince: [String: Date] = [:]
  let titlesFile: SessionTitlesFile?
  /// Child→parent links for nested worker sessions (TAM-246, ParentSessionStore.swift).
  var parentLinks: ParentSessionStore

  public init(
    broker: PermissionBroker? = nil,
    refreshInterval: Duration = .seconds(2),
    deltaCapacity: Int = 1024,
    startSeq: UInt64? = nil,
    parkingIn parkingDirectory: URL? = nil,
    stateDirectory: URL? = nil,
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    resumeClaimFile = stateDirectory?.appending(path: "resume-claims.json")
    self.broker = broker
    self.refreshInterval = refreshInterval
    log = startSeq.map { DeltaLog(capacity: deltaCapacity, startSeq: $0) } ?? DeltaLog(capacity: deltaCapacity)
    parkingFile = (stateDirectory ?? parkingDirectory).map(ParkingFile.init(directory:))
    parked = parkingFile?.load() ?? [:]
    titlesFile = (stateDirectory ?? parkingDirectory).map(SessionTitlesFile.init(directory:))
    customTitles = titlesFile?.load() ?? [:]
    parentLinks = ParentSessionStore(directory: stateDirectory)
    self.now = now
  }

  // MARK: Lifecycle

  /// Adds a source before `start()`. While running, use `add(_:)`, which also discovers it at once.
  public func register(_ source: any SessionSource) {
    loads[source.id] = SourceLoadState()
    inventories[source.id] = nil
    missingResumeSources.remove(source.id)
    sources.removeAll { $0.id == source.id }
    sources.append(source)
    if started {
      followChanges(of: source)
    }
  }

  /// Discovers every source once, then follows `changes()` ticks and the refresh timer.
  public func start() async {
    if let broker {
      await broker.setOnChange { [weak self] in await self?.recompute() }
    }
    started = true
    await refreshAll()
    for source in sources {
      followChanges(of: source)
    }
    let interval = refreshInterval
    tasks.append(Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: interval)
        await self?.refreshAll()
      }
    })
  }

  public func stop() {
    started = false
    modelSchedules.runner = nil
    tasks.forEach { $0.cancel() }
    tasks.removeAll()
    changeTasks.values.forEach { $0.cancel() }
    changeTasks.removeAll()
    subscribers.values.forEach { $0.finish() }
    subscribers.removeAll()
  }

  // MARK: Subscribers

  /// Atomically returns what the client needs first (a snapshot, or the deltas after `lastSeq`) and
  /// subscribes it to every later delta, so nothing is missed or sent twice.
  public func connect(lastSeq: UInt64?) -> Subscription {
    let initial: [ServerFrame] = if let lastSeq, let replay = log.frames(after: lastSeq) {
      replay
    } else {
      [.snapshot(seq: log.currentSeq, sessions: sessions)]
    }
    let (stream, continuation) = AsyncStream.makeStream(of: ServerFrame.self, bufferingPolicy: .unbounded)
    let id = UUID()
    subscribers[id] = continuation
    return Subscription(initial: initial, stream: stream, id: id)
  }

  public func disconnect(_ id: UUID) {
    subscribers.removeValue(forKey: id)?.finish()
  }

  // MARK: Reading

  /// The merged list, "needs you" first, then by most recent update.
  public var sessions: [SessionSummary] {
    merged.values.sorted { lhs, rhs in
      if lhs.updatedAt != rhs.updatedAt {
        return lhs.updatedAt > rhs.updatedAt
      }
      return lhs.id < rhs.id
    }
  }

  public var currentSeq: UInt64 {
    log.currentSeq
  }

  public func session(_ id: String) -> SessionSummary? {
    merged[id]
  }

  // MARK: Writing (only ever called for an explicit client action)

  /// Unbound terminal input can select or confirm the current permission. Only its bound answer may write.
  func requireUnpromptedInput(_ sessionID: String) async throws {
    if merged[sessionID]?.isPermissionPending != true, let broker, await broker.hasPendingRequests {
      await recompute()
    }
    guard let session = merged[sessionID] else { throw SourceError.unknownSession(sessionID) }
    guard !session.isPermissionPending else {
      throw WireError(
        code: .refused,
        message: "Review the pending permission request on its card or on the Mac.",
        noSessionInput: true
      )
    }
  }

  public func send(text: String, sessionID: String, forReceipt: Bool = false) async throws {
    let route: Route
    do {
      try await requireUnpromptedInput(sessionID)
      route = try self.route(for: sessionID, needs: .sendText)
    } catch where forReceipt {
      // The permission and routing checks cannot write input. An adapter error may follow a write.
      var refusal = ClientConnection.wireError(error)
      refusal.noSessionInput = true
      throw refusal
    }
    try await route.source.send(text: text, sessionID: route.rawID)
    await refresh(sourceID: route.source.id)
  }

  public func send(key: TerminalKey, sessionID: String) async throws {
    try await requireUnpromptedInput(sessionID)
    let route = try route(for: sessionID, needs: .sendKeys)
    try await route.source.send(key: key, sessionID: route.rawID)
    await refresh(sourceID: route.source.id)
  }

  /// Who answers `permissionID` on `sessionID`: the broker (a held hook), the owning source, or nobody.
  public func permissionOwner(sessionID: String, permissionID: String) async -> PermissionOwner {
    guard let session = merged[sessionID] else { return .unknownSession }
    guard session.codexConversationScope == nil, session.pendingPermission?.id == permissionID,
          session.source != Self.hookSourceID, session.source != "orca" else { return .stale }
    if let held = await broker?.held.first(where: { $0.request.id == permissionID }) {
      guard session.agent == held.agent.rawValue, session.source != "opencode",
            session.agentSessionID == held.claudeSessionID else { return .stale }
      if let route = routes[sessionID], let zmx = route.source as? ZmxSource,
         await (try? zmx.writableRecord(for: route.rawID)) == nil
      {
        return .stale
      }
      return .broker
    }
    guard let route = routes[sessionID] else { return .stale }
    return .source(route.source, rawID: route.rawID)
  }

  public func refreshAfterWrite(sourceID: String) async {
    await refresh(sourceID: sourceID)
  }

  // MARK: Hook signals

  public func record(_ signal: HookSignal) async {
    hookRevisions[signal.agentSessionID] = UUID()
    signals[signal.agentSessionID] = signal
    switch signal.activity {
    case .keep: break
    case let .set(line): hookActivities[signal.agentSessionID] = line
    case .clear: hookActivities[signal.agentSessionID] = nil
    }
    await recompute()
  }

  /// Adds PR badges to inbox rows. Call before `start()`.
  public func use(pullRequests: PullRequestProvider) {
    pullRequestProvider = pullRequests
    pullRequests.setOnChange { [weak self] in await self?.recompute() }
  }

  // MARK: Refresh and merge

  func refresh(sourceID: String) async {
    guard let source = sources.first(where: { $0.id == sourceID }) else { return }
    await load(source)
    await recompute()
  }

  private func expireHookSignals(at current: Date, keeping waits: Set<String>) {
    signals = signals.filter { id, signal in
      current.timeIntervalSince(signal.at) < Self.hookSessionLifetime || waits.contains(id)
    }
    hookRevisions = hookRevisions.filter { signals[$0.key] != nil }
    hookActivities = hookActivities.filter { signals[$0.key] != nil }
  }

  func recompute() async {
    let held = await broker?.held ?? []
    let current = now()
    var next = discoveredRowsWithHistory()
    // What the source itself reports, before hooks: a model switch re-reads exactly this (`modelSession`).
    modelSourceStates = next.mapValues(\.state)
    permissionWaitKeys = permissionWaits(in: next, previous: permissionWaitKeys, held: held)
    let missingIDs = permissionWaitKeys.filter { next[$0.key]?.agentSessionID == nil }
    let waits = Set(permissionWaitKeys.values)
    let identified = Set(permissionWaitKeys.filter { next[$0.key]?.agentSessionID != nil }.values)
    expireHookSignals(at: current, keeping: waits)
    let (matchedKeys, hookLines) = mergeHooks(
      into: &next, held: held, unidentifiedWaits: waits.subtracting(identified)
    )
    for id in missingIDs.keys {
      next[id]?.applyHookState(.needsYou(reason: .permission))
      next[id]?.pendingPermission = nil
      next[id]?.capabilities.remove(.answerPermission)
    }
    checkScreenEvidence(&next, keys: matchedKeys)
    decorateRows(&next, hookLines: hookLines)
    decorateActiveSubagents(&next, keys: matchedKeys, at: current)
    decorateModels(&next)
    decorateSheetInput(&next)
    decorateBroadcasts(&next, hookRevisions: hookRevisions)
    decorateSendQueuedNow(&next)
    decorateParking(&next, at: current)
    decorateCustomTitles(&next, at: current)
    parentLinks.apply(to: &next, at: current)
    decorateTranscriptPages(&next)
    hookKeys = matchedKeys
    Self.fitQuestions(&next)
    syncOrcaImageOwners(next)
    publish(next)
  }
}

/// Same file, so it reaches the actor's private log and subscribers.
extension SessionRegistry {
  private func publish(_ next: [String: SessionSummary]) {
    var frames: [ServerFrame] = []
    for (id, session) in next.sorted(by: { $0.key < $1.key }) where merged[id] != session {
      frames.append(.sessionUpdated(seq: log.nextSeq(), session: session))
      log.append(frames[frames.count - 1])
    }
    for id in merged.keys.sorted() where next[id] == nil {
      frames.append(.sessionRemoved(seq: log.nextSeq(), id: id))
      log.append(frames[frames.count - 1])
    }
    let allowed = Set(next.values.lazy.filter { !$0.isPermissionPending }.map(\.id))
    unpromptedSessions.withLock { $0 = allowed }
    merged = next
    reconcileResumeClaims()
    guard !frames.isEmpty else { return }
    for continuation in subscribers.values {
      for frame in frames {
        continuation.yield(frame)
      }
    }
  }
}
