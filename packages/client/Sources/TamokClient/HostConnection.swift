import Foundation
import TamokProtocol

/// Maintains a paired host connection, restores subscriptions on reconnect and never replays user writes.
public actor HostConnection {
  public typealias TransportFactory = @Sendable () -> any HostTransport
  public typealias Sleeper = @Sendable (Duration) async throws -> Void

  let store: HostStore
  public private(set) var terminalWindow: UUID?
  private let wantsTerminal: Bool
  private let wantsSizeControl: Bool
  private let wantsAgentMarks: Bool
  private var sizeClaim: UInt64 = 0
  private var sizeRequestNumber: UInt64 = 0
  private var sizeEpoch: UUID?
  private let deviceId: String
  private let makeTransport: TransportFactory
  let configuration: Configuration
  let sleeper: Sleeper
  let now: @Sendable () -> Date
  private let onPushKey: (@Sendable (PushPreviewKey) async -> Void)?

  var path: PathObservation
  private(set) var running = false
  private(set) var liveID: UUID?
  /// Bumped for every new run loop; work from an older loop stops when it sees a newer value.
  var generation = 0
  private var loopTask: Task<Void, Never>?
  var heartbeatTask: Task<Void, Never>?
  var transport: (any HostTransport)?
  private var handshakeDone = false
  var isLive = false
  var forceSnapshot = false
  var attempt = 0
  private var failedSince: Date?
  private(set) var lastFailure: String?
  /// When the attempt that is waiting for its first frame started; nil while none is.
  private(set) var attemptStartedAt: Date?
  var lastFrameAt = Date.distantPast
  /// Ping state for the round trip shown in the connection pill (HostConnection+Latency.swift).
  var nonce: UInt64 = 0
  var pingsInFlight: [UInt64: ContinuousClock.Instant] = [:]
  private(set) var subscriptions: [String: Subscription] = [:]
  /// When each transcript was last asked for, and last asked for again (TAM-179, HostConnection+Transcripts).
  var transcriptAsks: [String: TranscriptAsk] = [:]
  /// "Load earlier" requests in flight, one per session (TAM-179, HostConnection+TranscriptPages).
  var pageRequests: [String: String] = [:]
  /// Push state, re-sent on every connect (HostConnection+Push.swift).
  var push = PushState()

  // Only the active read can hold a reply. Removed on success, timeout and disconnect.
  var searchReads: [String: SearchRead] = [:]
  var conversationReads: [String: (request: CodexConversationRead, reply: CodexConversationPage?)] = [:]
  var approvalRead: (request: String?, reply: Data?) = (nil, nil)
  var historyRequest: String?
  var historyReply: ServerFrame?
  var inFlight: Set<String> = []
  /// Unfinished uploads by the caller's file ID (HostConnection+Attachments).
  var uploads: [String: UploadProgress] = [:]
  private var waiting: [String: CheckedContinuation<Result<Void, ConnectionError>, Never>] = [:]
  private var early: [String: Result<Void, ConnectionError>] = [:]
  private var timeouts: [String: Task<Void, Never>] = [:]

  public init(
    store: HostStore,
    deviceId: String,
    wantsSizeControl: Bool = false,
    wantsTerminal: Bool = false,
    wantsAgentMarks: Bool = false,
    configuration: Configuration = Configuration(),
    sleeper: @escaping Sleeper = { try await Task.sleep(for: $0) },
    now: @escaping @Sendable () -> Date = { Date() },
    pathUpdates: (@Sendable () -> AsyncStream<HostNetworkPath>)? = nil,
    onPushKey: (@Sendable (PushPreviewKey) async -> Void)? = nil,
    onPushRoute: PushRouteHandler? = nil,
    makeTransport: @escaping TransportFactory
  ) {
    path = PathObservation(updates: pathUpdates)
    push.onRoute = onPushRoute
    self.wantsTerminal = wantsTerminal
    self.wantsAgentMarks = wantsAgentMarks
    self.wantsSizeControl = wantsSizeControl
    self.store = store
    self.deviceId = deviceId
    self.configuration = configuration
    self.sleeper = sleeper
    self.now = now
    self.onPushKey = onPushKey
    self.makeTransport = makeTransport
  }

  // MARK: - Lifecycle

  public func start() {
    guard !running else { return }
    running = true
    generation += 1
    attempt = 0
    failedSince = nil
    lastFailure = nil
    monitorPath()
    launchLoop()
  }

  public func stop() async {
    running = false
    path.cancel()
    generation += 1
    loopTask?.cancel()
    loopTask = nil
    let current = generation
    await dropTransport(failing: .closed)
    guard current == generation, !running else { return }
    await store.setLinkQuality(.unknown)
    await store.setConnection(.idle)
  }

  /// Route handoffs keep the failure count. An explicit reconnect above starts a fresh backoff.
  func restartConnection() async {
    guard running else { return }
    generation += 1
    let current = generation
    loopTask?.cancel()
    path.connectedRoute = path.latest
    await dropTransport(failing: .closed)
    guard current == generation, running else { return }
    if path.latest == .unavailable {
      let since = failedSince ?? now()
      failedSince = since
      await store.setConnection(.offline(since: since, reason: "Network unavailable"), attempt: .noNetwork)
      return
    }
    if failedSince == nil {
      await store.setConnection(.connecting)
    }
    guard current == generation, running else { return }
    launchLoop()
  }

  // MARK: - Subscriptions

  public func subscribe(sessionId: String, transcript: Bool = true, screen: Bool = true) async {
    subscriptions[sessionId] = Subscription(transcript: transcript, screen: screen)
    transcriptAsks[sessionId] = TranscriptAsk(subscribedAt: now())
    if transcript {
      await store.beginTranscriptSync(sessionId)
    }
    await sendIfConnected(.subscribe(sessionId: sessionId, transcript: transcript, screen: screen))
  }

  public func unsubscribe(sessionId: String) async {
    guard subscriptions.removeValue(forKey: sessionId) != nil else {
      return
    }
    await store.endTranscriptSync(sessionId)
    await sendIfConnected(.unsubscribe(sessionId: sessionId))
  }

  /// Sends a frame that needs no answer when connected; dropped otherwise (it is re-sent on connect).
  func sendIfConnected(_ frame: ClientFrame) async {
    if handshakeDone, let transport {
      try? await transport.send(frame)
    }
  }
}

extension HostConnection {
  private func launchLoop() {
    let current = generation
    loopTask = Task { await self.runLoop(generation: current) }
  }

  private func runLoop(generation current: Int) async {
    while running, current == generation, !Task.isCancelled {
      let transport = makeTransport()
      self.transport = transport
      path.beginHandshake(on: transport, timeout: configuration.staleAfter)
      attemptStartedAt = now()
      let underWay = ConnectionAttempt.running(since: attemptStartedAt ?? now(), lastFailure: lastFailure)
      if failedSince == nil {
        await store.setConnection(.connecting, attempt: underWay)
      } else {
        await store.setAttempt(underWay)
      }
      do {
        try ensureCurrent(current)
        try await handshake(transport, generation: current)
        try await receiveLoop(transport, generation: current)
      } catch {
        guard current == generation else {
          return
        }
        if error == .unauthorized {
          running = false
          path.cancel()
          await dropTransport(failing: .unauthorized)
          guard current == generation else { return }
          await store.setConnection(.unauthorized)
          return
        }
        await dropTransport(failing: error)
        guard current == generation else { return }
        let since = failedSince ?? now()
        failedSince = since
        attempt += 1
        let state: ConnectionState = attempt >= configuration.offlineAfterAttempts
          ? .offline(since: since, reason: error.message)
          : .reconnecting(since: since, attempt: attempt)
        let delay = configuration.backoff(attempt: attempt)
        path.retryDeadline = .now + delay
        lastFailure = error.message
        let next = now().addingTimeInterval(delay / .seconds(1))
        await store.setConnection(state, attempt: .waiting(until: next, reason: error.message))
        do {
          try await sleeper(delay)
        } catch {
          return
        }
      }
    }
  }

  private func handshake(_ transport: any HostTransport, generation current: Int) async throws(ConnectionError) {
    try await transport.connect()
    try ensureCurrent(current)
    let lastSeq = forceSnapshot ? nil : await store.lastSeq
    try ensureCurrent(current)
    var hello = Hello(deviceId: deviceId, lastSeq: lastSeq)
    terminalWindow = wantsTerminal ? UUID() : nil
    hello.terminalWindow = terminalWindow
    Self.askFor(&hello, agentMarks: wantsAgentMarks, sizeControl: wantsSizeControl, configuration: configuration)
    try await transport.send(.hello(hello))
    try ensureCurrent(current)
    handshakeDone = true
    try await restoreSubscriptions(on: transport)
    if let viewing = push.viewing {
      try await transport.send(.viewing(sessionId: viewing))
    }
    try await sendPing(transport)
  }

  private func receiveLoop(_ transport: any HostTransport, generation current: Int) async throws(ConnectionError) {
    while true {
      let frame: ServerFrame
      let partial: Bool
      do {
        (frame, partial) = try await transport.receiveUpdate()
      } catch {
        try ensureCurrent(current)
        guard await skips(error) else {
          throw error
        }
        continue
      }
      try ensureCurrent(current)
      lastFrameAt = now()
      if !isLive {
        path.receivedFirstFrame()
        isLive = true
        attempt = 0
        failedSince = nil
        lastFailure = nil
        attemptStartedAt = nil
        liveID = UUID()
        await store.setConnection(.live, liveID: liveID)
        try ensureCurrent(current)
        startHeartbeat(generation: current)
      }
      await learnPushRoute(from: frame)
      try ensureCurrent(current)
      switch frame {
      case let .sizeEpoch(epoch): sizeEpoch = epoch
      case let .writeResult(requestId, error):
        resolve(requestId, error.map { .failure(.server($0)) } ?? .success(()))
      case let .error(error) where error.code == .unauthorized || error.code == .notPaired:
        throw .unauthorized
      case let .pong(nonce):
        await receivedPong(nonce)
      case let .pushKey(key) where key.isValid:
        await onPushKey?(key)
      default:
        keepSearchReply(frame)
        keepApprovalReply(frame)
        keepHistoryReply(frame)
        keepConversationReply(frame)
      }
      try ensureCurrent(current)
      await apply(frame, partial: partial, at: lastFrameAt)
    }
  }

  private func ensureCurrent(_ current: Int) throws(ConnectionError) {
    if current != generation || !running {
      throw .closed
    }
  }

  private func dropTransport(failing error: ConnectionError) async {
    attemptStartedAt = nil
    path.cancelHandshakeDeadline()
    heartbeatTask?.cancel()
    heartbeatTask = nil
    terminalWindow = nil
    sizeEpoch = nil
    handshakeDone = false
    push.route = nil
    liveID = nil
    isLive = false
    pingsInFlight.removeAll()
    let old = transport
    transport = nil
    failAllWrites(error)
    await old?.close()
  }
}

// MARK: - Writes (only ever called from a user's tap)

public extension HostConnection {
  func nextSizeOwner(epoch: UUID, pane: UUID) -> SizeOwner {
    sizeClaim += 1
    return SizeOwner(epoch: epoch, pane: pane, claim: sizeClaim)
  }

  func sizeControl(_ action: SizeAction, owner: SizeOwner, sessionId: String) async throws(ConnectionError) {
    guard wantsSizeControl, sizeEpoch == owner.epoch else {
      throw .server(WireError(code: .stalePrompt, message: "Size control expired. Take control again."))
    }
    sizeRequestNumber += 1
    let id = String(sizeRequestNumber)
    try await write(
      .sizeControl(requestId: id, sessionId: sessionId, owner: owner, action: action),
      id: id,
      pending: nil
    )
  }

  /// Sends `frame` and waits for the `writeResult` of `id`. `pending` is shown in the store while it runs
  /// (session writes only). `extraTimeout` extends the request timeout for writes the host takes time over.
  internal func write(
    _ frame: ClientFrame,
    id: String,
    pending: PendingWrite?,
    extraTimeout: Duration = .zero,
    expectedLiveID: UUID? = nil
  ) async throws(ConnectionError) {
    guard handshakeDone, let transport, expectedLiveID == nil || liveID == expectedLiveID else {
      throw .notConnected
    }
    inFlight.insert(id)
    if let pending {
      await store.beginWrite(pending)
    }
    let result: Result<Void, ConnectionError>
    do {
      try await transport.send(frame)
      result = await awaitResult(id, timeout: configuration.requestTimeout + extraTimeout)
    } catch {
      result = .failure(error)
    }
    inFlight.remove(id)
    early[id] = nil
    if pending != nil {
      await store.endWrite(id: id)
    }
    try result.get()
  }

  private func awaitResult(_ id: String, timeout: Duration) async -> Result<Void, ConnectionError> {
    if let result = early.removeValue(forKey: id) {
      return result
    }
    let sleeper = sleeper
    return await withCheckedContinuation { continuation in
      waiting[id] = continuation
      timeouts[id] = Task {
        do {
          try await sleeper(timeout)
        } catch {
          return
        }
        self.resolve(id, .failure(.timeout))
      }
    }
  }

  func resolve(_ id: String, _ result: Result<Void, ConnectionError>) {
    timeouts.removeValue(forKey: id)?.cancel()
    if let continuation = waiting.removeValue(forKey: id) {
      continuation.resume(returning: result)
    } else if inFlight.contains(id) {
      early[id] = result
    }
  }

  private func failAllWrites(_ error: ConnectionError) {
    for id in inFlight {
      resolve(id, .failure(error))
    }
  }
}
