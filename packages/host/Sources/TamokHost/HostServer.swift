import Foundation
import Hummingbird
import HummingbirdWebSocket
import NIOPosix
import TamokProtocol

/// Request context: Hummingbird's core storage, the WebSocket handler slot, and the TCP peer address
/// (used to accept only loopback peers).
public struct TamokRequestContext: RequestContext, WebSocketRequestContext {
  public var coreContext: CoreRequestContextStorage
  public let webSocket: WebSocketHandlerReference<Self>
  public let peerIP: String?
  let trustedHookPeer: @Sendable () async throws -> Bool

  public init(source: ApplicationRequestContextSource) {
    coreContext = .init(source: source)
    webSocket = .init()
    let channel = source.channel
    peerIP = channel.remoteAddress?.ipAddress
    trustedHookPeer = {
      try await channel.eventLoop.submit {
        try channel.pipeline.syncOperations
          .withUnsafeTransportIfAvailable(of: Int32.self, HookSocket.trustedPeer) == true
      }.get()
    }
  }
}

enum HeaderNames {
  /// `HTTPField.Name`, reached through the type Hummingbird re-exports (HTTPTypes is not imported directly).
  typealias Name = HTTPFields.Element.Name

  static let tailscaleLogin = name("Tailscale-User-Login")
  static let zmxSession = name("X-Tamok-Zmx-Session")
  /// Hook endpoints accept local processes only and refuse requests carrying these proxy headers.
  static let proxied = ["X-Forwarded-For", "X-Forwarded-Host", "X-Forwarded-Proto", "Forwarded", "Tailscale-User-Login"]
    .map(name)
  static let origin = name("Origin")

  private static func name(_ text: String) -> Name {
    guard let name = Name(text) else { preconditionFailure("Invalid header name \(text)") }
    return name
  }
}

/// The host's HTTP and WebSocket server (Hummingbird). Binds 127.0.0.1 only; the tailnet reaches it
/// through `tailscale serve`, which proxies to loopback and adds the identity header.
public struct HostServer: Sendable {
  let clock: any Clock<Duration>
  public let config: HostConfig
  let agentSearch: AgentSearchIndex
  let groups: InboxGroupStore
  let terminalOwners = TerminalOwners()
  let pageReads = TranscriptPageReads()
  let sockets = OpenSockets()
  let listeners = ServerListeners()
  let boundPort = SharedValue<Int?>(nil)
  /// What the host typed for each session's live draft (TAM-133). In memory only.
  let liveDrafts = LiveDraftStore()
  public let liveClients = LiveClients()
  public let registry: SessionRegistry
  public let broker: PermissionBroker
  public let devices: DeviceStore
  public let audit: AuditLog
  public let gate: WriteGate
  public let starts: StartService
  /// Which session each connected client shows (`ClientFrame.viewing`); read by the push notifier.
  public let presence: SessionPresence
  /// Present only when push is on; serves `ClientFrame.requestTestPush`.
  public let push: PushNotifier?
  /// Present when this run pushes through the relay (TAM-147); deletes registrations a device replaced.
  public let pushRelay: PushRelaySender?
  /// Optional njunis earnings; nil when the integration is off.
  public let earnings: EarningsSource?
  /// The host's name and power for the app's connection pill (TAM-21).
  public let hostStatus: HostStatusSource
  /// CPU and memory per session, sampled only while a client asked for it (TAM-137).
  public let resources: SessionResourceSource
  let localModels: LocalModelSource?
  /// E2E controls (`/fixtures/*`); nil unless the host runs `serve --fixtures`.
  public let fixtures: FixtureControl?
  /// Today's agent figures (TAM-49); nil sends none.
  public let today: TodayTracker?
  /// Claude Code and Codex usage limits (TAM-45); nil sends none.
  public let limits: UsageLimitsSource?
  /// The Changes tab and commit box (TAM-23).
  public let changes: ChangesService
  /// Repositories and folders, including idle ones, and their logos (TAM-22); nil sends none.
  public let repos: RepoCatalogSource?
  /// On-demand bounded Git worktree storage inspection and safe removal.
  public let worktreeCleanup: WorktreeCleanupService
  let agentMarks: InstalledAgentMarkSource?
  /// Settings from the phone (TAM-50); nil answers those frames with `notSupported`.
  public let settings: HostSettingsService?
  /// Uploads from the composer and file previews in the chat (TAM-25).
  public let attachments: AttachmentService
  /// Host-local scheduled automations and optional `gh` watchers (TAM-249).
  public let automations: AutomationScheduler
  /// Cross-host session handoff exporter and isolated worktree importer.
  public let handoff: SessionHandoffService
  let portForward: PortForwardService?
  /// Asks the allocator for free pages back after startup and when the last client leaves; nil without a runtime.
  let memoryTrim: HostMemoryTrim?

  public init(
    config: HostConfig,
    clock: any Clock<Duration> = .continuous,
    registry: SessionRegistry,
    broker: PermissionBroker,
    devices: DeviceStore,
    audit: AuditLog,
    gate: WriteGate = WriteGate(),
    presence: SessionPresence = SessionPresence(),
    push: PushNotifier? = nil,
    earnings: EarningsSource? = nil,
    hostStatus: HostStatusSource? = nil,
    resources: SessionResourceSource? = nil,
    fixtures: FixtureControl? = nil,
    today: TodayTracker? = nil,
    limits: UsageLimitsSource? = nil,
    changes: ChangesService = ChangesService(),
    repos: RepoCatalogSource? = nil,
    worktreeCleanup: WorktreeCleanupService? = nil,
    agentMarks: InstalledAgentMarkSource? = nil,
    settings: HostSettingsService? = nil,
    attachments: AttachmentService? = nil,
    pushRelay: PushRelaySender? = nil,
    groups: InboxGroupStore? = nil,
    automations: AutomationScheduler? = nil,
    automationsFile: URL? = nil,
    githubLookups: GitHubLookups? = nil,
    portForward: PortForwardService? = nil,
    handoff: SessionHandoffService? = nil,
    memoryTrim: HostMemoryTrim? = nil
  ) {
    self.attachments = attachments ?? AttachmentService(
      store: AttachmentStore(dataDirectory: config.dataDirectory, retentionDays: config.attachmentRetentionDays),
      changes: changes
    )
    let isolated = config.keeper?.only == true || config.isolatedZmx
    var searchConfig = config
    if fixtures != nil {
      searchConfig.dataDirectory = config.dataDirectory.appending(path: "FixtureSearch")
    }
    let index = AgentSearchIndex(
      config: searchConfig, isolated: isolated,
      home: fixtures == nil ? FileManager.default.homeDirectoryForCurrentUser : searchConfig.dataDirectory
    )
    agentSearch = index
    self.clock = clock
    self.config = config
    self.groups = groups ?? InboxGroupStore(directory: config.dataDirectory)
    self.repos = repos; self.agentMarks = agentMarks; self.memoryTrim = memoryTrim
    self.worktreeCleanup = worktreeCleanup ?? WorktreeCleanupService(requireExistingPaths: fixtures == nil)
    self.changes = changes
    self.settings = settings
    self.fixtures = fixtures
    localModels = isolated ? nil : fixtures == nil
      ? LocalModelSource() : LocalModelSource(read: { _ in throw URLError(.cannotConnectToHost) })
    self.today = today
    self.limits = limits
    self.earnings = earnings
    self.hostStatus = hostStatus ?? HostStatusSource(hostName: config.hostName)
    self.resources = resources ?? SessionResourceSource { [registry] in await registry.processRoots() }
    self.registry = registry
    self.broker = broker
    self.devices = devices
    self.audit = audit
    self.gate = gate
    starts = StartService(
      registry: registry, repos: repos, gate: gate, devices: devices, audit: audit, fixtureMode: fixtures != nil,
      indexedConversation: { try await index.canResume($0, agent: $1, folder: $2) },
      conversations: config.keeper?.only == true ? { @Sendable _ in [] } : nil
    )
    self.presence = presence; self.push = push; self.pushRelay = pushRelay; self.portForward = portForward
    self.automations = automations ?? AutomationScheduler.makeDefault(.init(
      fileURL: automationsFile ?? AutomationStore.fileURL(in: config.dataDirectory),
      starts: starts, repos: repos, groups: self.groups, limits: limits,
      lookups: githubLookups ?? GitHubLookups(allowed: config.githubLookups == true), push: push, audit: audit,
      hostName: { await settings?.live.hostName ?? config.hostName },
      pushPreview: { await settings?.live.pushPreview ?? config.pushPreview }, clock: clock
    ))
    self.handoff = handoff ?? SessionHandoffService.makeDefault(
      registry: registry, changes: changes, repos: repos, audit: audit
    )
  }

  /// One attempt to serve on `port`. `run` in HostServer+Port.swift picks the port, owns the event loops and holds the
  /// hook socket's lease (`withHookLease`) across attempts.
  func serve(
    port: Int, eventLoops: MultiThreadedEventLoopGroup, hookAddress address: URL,
    onRunning: @escaping @Sendable (Int) async -> Void
  ) async throws {
    defer { unlink(address.path) }
    let (hookReady, readySignal) = AsyncStream<Void>.makeStream()
    // A stopping host removes its hook socket while it still holds the lease, so no newer host has bound it yet.
    listeners.whenStopped { unlink(address.path) }
    let hooks = Application(
      router: hookRouter(), configuration: .init(address: .unixDomainSocket(path: address.path)),
      onServerRunning: { [listeners] channel in
        listeners.listening { channel.close(promise: nil) }
        readySignal.finish()
      },
      eventLoopGroupProvider: .shared(eventLoops)
    )
    let router = buildRouter()
    let app = Application(
      router: router,
      server: .http1WebSocketUpgrade(
        webSocketRouter: router,
        configuration: .init(ws: .init(
          maxFrameSize: WireLimits.maxFrameBytes,
          autoPing: .enabled(timePeriod: .seconds(30))
        ))
      ),
      configuration: .init(address: .hostname("127.0.0.1", port: port), serverName: nil),
      onServerRunning: { [listeners, memoryTrim] channel in
        listeners.listening { channel.close(promise: nil) }
        for await _ in hookReady {}
        guard !Task.isCancelled else { return }
        let actualPort = channel.localAddress?.port ?? port
        boundPort.set(actualPort)
        await onRunning(actualPort)
        await memoryTrim?.serverStarted()
      },
      eventLoopGroupProvider: .shared(eventLoops)
    )
    try await Self.run(app, besideHooks: hooks)
  }

  func buildRouter() -> Router<TamokRequestContext> {
    let router = Router(context: TamokRequestContext.self)
    router.get("/v1/health") { _, _ -> Response in
      let body = #"{"status":"ok","version":"\#(HostInfo.version)","protocolVersion":\#(ProtocolVersion.current)}"#
      return Self.json(Data(body.utf8))
    }
    // Same auth as /v1/ws. A refused WebSocket upgrade always answers 400 (hummingbird-websocket 2.8.1),
    // so clients call this to tell a revoked token (401) from an identity refusal (403).
    router.get("/v1/device") { request, context -> Response in
      try checkClientPeer(request, context)
      let device = try await authenticateDevice(request)
      let body = try JSONEncoder().encode(["deviceId": device.id, "name": device.name])
      return Self.json(body)
    }
    router.post("/v1/pair") { request, context -> Response in
      try await pair(request, context)
    }
    router.ws("/v1/ws") { request, context in
      try checkClientPeer(request, context)
      _ = try await authenticateDevice(request)
      return .upgrade([:])
    } onUpgrade: { inbound, outbound, context in
      guard let device = try? await authenticateDevice(context.request) else { return }
      await runClient(deviceId: device.id, inbound: inbound, outbound: outbound)
    }
    addTerminalRoute(to: router)
    addAutomationRoutes(to: router)
    addHandoffRoutes(to: router)
    fixtures?.addRoutes(to: router, audit: audit, hostName: config.hostName)
    return router
  }

  private func runClient(
    deviceId: String, inbound: WebSocketInboundStream, outbound: WebSocketOutboundWriter
  ) async {
    await liveClients.opened()
    await memoryTrim?.clientsChanged(liveClients.count)
    let socket = await sockets.opened(outbound)
    let outbox = Outbox(budget: config.outboxBudget)
    await withTaskGroup(of: Void.self) { group in
      group.addTask {
        let connection = ClientConnection(server: self, deviceId: deviceId, outbox: outbox)
        await connection.run(inbound: inbound, outbound: outbound)
      }
      group.addTask {
        // A reader too slow for the outbox's budget, or a stalled send, ends the connection. The client
        // reconnects and resumes from a snapshot.
        let ending = await outbox.ended()
        if ending == .overflow || ending == .stalled {
          FileHandle.standardError.write(Data("ws closed: outbox \(ending)\n".utf8))
        }
      }
      group.addTask {
        // The CLI can revoke through a separate DeviceStore while this socket is idle.
        while await devices.contains(id: deviceId) {
          do { try await Task.sleep(for: .seconds(1)) } catch { return }
        }
        try? await outbound.close(.policyViolation, reason: ConnectionCloseReason.unpaired)
      }
      _ = await group.next()
      outbox.finish() // `ended()` ignores cancellation; a client gone before `hello` never ends the outbox.
      group.cancelAll()
    }
    // A frame from a device that was just unpaired ends the connection before the check above has noticed. Say why
    // here too; after that check has closed the socket this does nothing.
    if await !devices.contains(id: deviceId) {
      try? await outbound.close(.policyViolation, reason: ConnectionCloseReason.unpaired)
    }
    await sockets.closed(socket)
    await liveClients.closed()
    await memoryTrim?.clientsChanged(liveClients.count)
  }

  // MARK: Auth

  static func isLoopback(_ ip: String?) -> Bool {
    guard let ip else { return false }
    return ip == "127.0.0.1" || ip == "::1" || ip == "::ffff:127.0.0.1"
  }

  /// /v1/pair and /v1/ws: the peer must be loopback (tailscale serve proxies to loopback); a present
  /// `Tailscale-User-Login` must be allow-listed; when identity is required it must be present.
  func checkClientPeer(_ request: Request, _ context: TamokRequestContext) throws {
    guard Self.isLoopback(context.peerIP) else { throw HTTPError(.forbidden) }
    if let login = request.headers[HeaderNames.tailscaleLogin] {
      if !config.allowedTailscaleLogins.isEmpty, !config.allowedTailscaleLogins.contains(login) {
        throw HTTPError(.forbidden)
      }
    } else if config.requireTailscaleIdentity {
      throw HTTPError(.forbidden)
    }
  }

  func authenticateDevice(_ request: Request) async throws -> DeviceRecord {
    guard let header = request.headers[.authorization], header.hasPrefix("Bearer ") else {
      throw HTTPError(.unauthorized)
    }
    let token = String(header.dropFirst("Bearer ".count)).trimmingCharacters(in: .whitespaces)
    guard let device = await devices.authenticate(token: token) else { throw HTTPError(.unauthorized) }
    return device
  }
}

extension HostServer {
  // MARK: Handlers

  func pair(_ request: Request, _ context: TamokRequestContext) async throws -> Response {
    try checkClientPeer(request, context)
    guard request.headers[HeaderNames.origin] == nil else { throw HTTPError(.forbidden) }
    let buffer = try await request.body.collect(upTo: 4096)
    guard let body = try? WireCoding.decoder().decode(PairRequest.self, from: Data(buffer.readableBytesView)) else {
      throw HTTPError(.badRequest)
    }
    do {
      let paired = try await devices.pair(code: body.code, deviceName: body.deviceName)
      let response = await PairResponse(
        deviceId: paired.deviceId,
        token: paired.token,
        hostName: settings?.live.hostName ?? config.hostName,
        pushKey: paired.pushKey
      )
      return try Self.json(WireCoding.wireEncoder().encode(response))
    } catch DeviceStoreError.tooManyAttempts {
      throw HTTPError(.tooManyRequests)
    } catch DeviceStoreError.invalidCode {
      throw HTTPError(.unauthorized)
    }
  }
}

extension HostServer {
  static func json(_ data: Data) -> Response {
    Response(
      status: .ok,
      headers: [.contentType: "application/json"],
      body: .init(byteBuffer: ByteBuffer(bytes: data))
    )
  }
}
