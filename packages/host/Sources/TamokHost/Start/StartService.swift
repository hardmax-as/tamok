import Foundation
import TamokProtocol

/// Owns start idempotency across connections, including requests still in flight. Every mutation passes
/// through the existing WriteGate; reads never do. No start is scheduled or retried in the background.
public actor StartService {
  public typealias ConversationReader = @Sendable (String) async -> [RecentConversation]
  let registry: SessionRegistry
  private let repos: RepoCatalogSource?
  private let gate: WriteGate
  private let devices: DeviceStore
  private let audit: AuditLog
  private let indexedConversation: @Sendable (UUID, StartAgent, String) async throws -> Bool
  private let conversations: ConversationReader
  private let fixtureMode: Bool
  private var requests: [String: Task<StartSessionResult, Never>] = [:]
  private var completed: [String] = []
  private var active = 0
  private var modelCatalog = StartModelCatalog()
  var briefWait = StartBriefWait()

  func detectInstalledAgents(
    locate: @escaping @Sendable (StartAgent) -> String? = StartModelCatalog.findExecutable
  ) async {
    var catalog = StartModelCatalog(locate: locate)
    await catalog.detect()
    modelCatalog = catalog
  }

  public init(
    registry: SessionRegistry, repos: RepoCatalogSource?, gate: WriteGate,
    devices: DeviceStore, audit: AuditLog, fixtureMode: Bool = false,
    indexedConversation: @escaping @Sendable (UUID, StartAgent, String) async throws -> Bool = { _, _, _ in false },
    conversations: ConversationReader? = nil
  ) {
    self.registry = registry
    self.repos = repos
    self.gate = gate
    self.devices = devices
    self.audit = audit
    self.indexedConversation = indexedConversation
    self.fixtureMode = fixtureMode
    let reader = RecentConversations()
    if let conversations {
      self.conversations = conversations
    } else if fixtureMode {
      self.conversations = { _ in [] }
    } else {
      self.conversations = { await reader.list(path: $0) }
    }
  }

  public func options(requestId: String, repoId: String, path: String) async throws -> StartOptions {
    _ = try await place(StartPlace(repoId: repoId, path: path))
    var targets: [StartTarget] = []
    for source in await registry.startSources() {
      if let found = try? await source.startTargets(path: path) {
        targets += found
      }
      if targets.count >= WireLimits.maxStartTargets {
        break
      }
    }
    var options = await StartOptions(
      requestId: requestId, repoId: repoId, path: path,
      targets: Array(Self.orderedStartTargets(targets).prefix(WireLimits.maxStartTargets)),
      conversations: Array(conversations(path).prefix(WireLimits.maxRecentConversations)),
      launchModels: Dictionary(uniqueKeysWithValues: [StartAgent.claude, .codex].map {
        ($0.rawValue, modelCatalog.options(for: $0, fixtures: fixtureMode))
      }),
      supportsOpenCode: fixtureMode || modelCatalog.verifiedInstallation(for: .opencode) != nil,
      supportsPi: fixtureMode || modelCatalog.verifiedInstallation(for: .pi) != nil
    )
    options.managedShell = await shellSource()?.availableShell()
    // `AgentLaunch` checks a chosen mode against these and passes its flags; nothing else changes the launch.
    options.permissionModes = Dictionary(uniqueKeysWithValues: [StartAgent.claude, .codex].map {
      ($0.rawValue, StartPermission.choices(for: $0))
    })
    return options
  }

  public func start(
    _ request: StartSessionRequest, requestId: String, deviceId: String, conversationId: String? = nil,
    settings: StartSettings? = nil
  ) async -> StartSessionResult {
    await start(.agent(request, conversationId, settings), requestId: requestId, deviceId: deviceId)
  }

  /// A start from the `tamok` command on this Mac (`HostServer.localStart`), recorded as `LocalCommand.deviceId`: the
  /// same gate, idempotency and audit as a phone's start. Only the host's local socket calls it, and that socket admits
  /// nothing but the host's own executable.
  func startLocally(
    _ request: StartSessionRequest, requestId: String, parentSessionId: String? = nil
  ) async -> StartSessionResult {
    let intent = StartIntent.agent(request, nil, nil, parentSessionId: parentSessionId)
    return await start(intent, requestId: requestId, deviceId: LocalCommand.deviceId, local: true)
  }

  func start(
    _ request: StartIntent, requestId: String, deviceId: String, local: Bool = false
  ) async -> StartSessionResult {
    guard !requestId.isEmpty, requestId.utf8.count <= 128, !requestId.contains("\0") else {
      return StartSessionResult(
        requestId: String(requestId.prefix(128)),
        error: WireError(code: .refused, message: "Invalid request id.")
      )
    }
    // A paired device, or the local command; no phone can claim the local command's id.
    var allowed = local
    if !allowed, deviceId != LocalCommand.deviceId {
      allowed = await devices.contains(id: deviceId)
    }
    guard allowed else {
      try? await log(
        request,
        device: deviceId,
        kind: request.kind,
        result: "unauthorized"
      )
      return StartSessionResult(
        requestId: requestId,
        error: WireError(code: .unauthorized, message: "This device was unpaired.")
      )
    }
    let key = deviceId + "\0" + requestId
    if let pending = requests[key] {
      return await pending.value
    }
    guard active < 8 else {
      return StartSessionResult(
        requestId: requestId,
        error: WireError(code: .rateLimited, message: "Too many starts are in progress.")
      )
    }
    active += 1
    let task = Task {
      await execute(
        request,
        requestId: requestId,
        deviceId: deviceId
      )
    }
    requests[key] = task
    let result = await task.value
    active -= 1
    completed.append(key)
    if completed.count > 512 {
      requests.removeValue(forKey: completed.removeFirst())
    }
    return result
  }

  private func execute(
    _ request: StartIntent, requestId: String, deviceId: String
  ) async -> StartSessionResult {
    let kind = request.kind
    if let refusal = await admit(request, requestId: requestId, deviceId: deviceId, kind: kind) {
      return refusal
    }
    var result = StartSessionResult(requestId: requestId)
    do {
      switch request {
      case let .shell(place, shell):
        _ = try await self.place(place)
        guard place.newBranch == nil, let source = await shellSource(), await source.availableShell() == shell else {
          throw WireError(code: .notSupported, message: "Managed shell start is unavailable.")
        }
        try await authorize(request, device: deviceId)
        let id = try await source.startShell(cwd: place.path, shell: shell, device: deviceId, requestId: requestId)
        result.sessionId = source.id + ":" + id
        result.cwd = place.path
        await registry.refreshAfterWrite(sourceID: source.id)
      case let .agent(agent, conversationId, settings, parentSessionId):
        try await launchAgent(
          agent, conversation: conversationId, settings: settings,
          parentSessionId: parentSessionId, deviceId: deviceId, result: &result
        )
      }
    } catch {
      var failure = ClientConnection.wireError(error)
      if request.place.newBranch != nil, let path = result.cwd {
        failure.message += " The new worktree remains at \(path)."
      }
      result.error = failure
    }
    try? await log(
      request,
      device: deviceId,
      kind: kind,
      result: result.error?.code.rawValue ?? "ok",
      sessionId: result.sessionId ?? ""
    )
    await gate.record(deviceId: deviceId, requestId: requestId, result: result.error)
    return result
  }

  private func shellSource() async -> (any ManagedShellStarting)? {
    await registry.startSources().compactMap { $0 as? any ManagedShellStarting }.first
  }

  private func authorize(_ request: StartIntent, device: String) async throws {
    try await log(request, device: device, kind: request.kind, result: "requested")
    guard await stillAuthorized(device) else {
      throw WireError(code: .unauthorized, message: "This device was unpaired.")
    }
  }

  /// A device that is still paired, or the local command: `start` admits that id only from `startLocally`.
  private func stillAuthorized(_ device: String) async -> Bool {
    if device == LocalCommand.deviceId {
      return true
    }
    return await devices.contains(id: device)
  }

  private func admit(
    _ request: StartIntent, requestId: String, deviceId: String, kind: AuditEntry.Kind
  ) async -> StartSessionResult? {
    let admission = await gate.admit(
      deviceId: deviceId,
      requestId: requestId,
      sessionId: "start:" + request.place.repoId
    )
    switch admission {
    case let .duplicate(error):
      return StartSessionResult(
        requestId: requestId,
        error: error ?? WireError(code: .refused, message: "That request id was already used.")
      )
    case .rateLimited:
      let error = WireError(code: .rateLimited, message: "At most 5 starts per 10 seconds per repository.")
      try? await log(request, device: deviceId, kind: kind, result: error.code.rawValue)
      return StartSessionResult(requestId: requestId, error: error)
    case .proceed:
      return nil
    }
  }

  private func place(_ value: StartPlace) async throws -> RepoEntry {
    guard value.repoId.count <= WireLimits.maxPathCharacters, value.path.count <= WireLimits.maxPathCharacters,
          value.path.hasPrefix("/"), !value.path.contains("\0"),
          let repo = await repos?.latest?.catalog.repos.first(where: { $0.id == value.repoId }),
          value.path == repo.id || repo.worktrees?.contains(where: { $0.path == value.path }) == true,
          value.newBranch == nil || (repo.kind == .git && value.path == repo.id)
    else { throw WireError(code: .refused, message: "Choose a folder or worktree from this host's catalog.") }
    if !fixtureMode {
      var directory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: value.path, isDirectory: &directory), directory.boolValue
      else { throw WireError(code: .refused, message: "That folder no longer exists.") }
    }
    return repo
  }

  private func log(
    _ request: StartIntent,
    device: String,
    kind: AuditEntry.Kind,
    result: String,
    sessionId: String = ""
  ) async throws {
    try await audit.append(AuditEntry(
      time: Date(), deviceId: device, sessionId: sessionId, kind: kind, byteCount: request.byteCount,
      result: result
    ))
  }
}

private extension StartService {
  func launchAgent(
    _ agent: StartSessionRequest, conversation: String?, settings: StartSettings?,
    parentSessionId: String? = nil, deviceId: String, result: inout StartSessionResult
  ) async throws {
    let validParent = try await registry.validateOptionalParent(parentSessionId)
    let identity = ResumeConversation(agent: agent.agent, id: conversation)
    if let identity {
      try await registry.checkResumeAvailability(identity)
    }
    let repo = try await place(agent.place)
    let (source, launch) = try await prepare(agent, conversationId: conversation, settings: settings)
    try await authorize(.agent(agent, conversation, settings, parentSessionId: validParent), device: deviceId)
    var prepared = launch
    if let branch = agent.place.newBranch {
      prepared.cwd = try await source.createStartWorktree(repo: repo, branch: branch)
      try StartWorktrees.checkDestination(prepared.cwd, repo: repo)
      result.cwd = prepared.cwd
    }
    let rawId = try await startPrepared(
      prepared, source: source, target: agent.targetId, identity: identity, device: deviceId
    )
    let sessionId = rawId.hasPrefix(source.id + ":") ? rawId : source.id + ":" + rawId
    result.sessionId = sessionId
    result.cwd = prepared.cwd
    await registry.refreshAfterWrite(sourceID: source.id)
    let started = await resolveStartedSession(sessionId, source: source, waitForZmx: prepared.brief.isEmpty)
    if let settings, let started {
      await registry.rememberLaunchModel(settings, agent: agent.agent, session: started)
    }
    if source is ZmxSource {
      result.sessionId = started?.id
    }
    try await deliverBrief(prepared.brief, sessionId: sessionId, sourceId: source.id, expectedAgent: agent.agent)
    if started == nil, let discovered = await startedSession(sessionId) {
      result.sessionId = discovered.id
      if let settings {
        await registry.rememberLaunchModel(settings, agent: agent.agent, session: discovered)
      }
    }
    if let validParent, let childId = result.sessionId {
      try await registry.linkParent(childId: childId, parentId: validParent)
    }
  }

  private func startPrepared(
    _ prepared: AgentLaunch, source: any SessionSource, target: String, identity: ResumeConversation?, device: String
  ) async throws -> String {
    let claimID: UUID? = if let identity {
      try await registry.claimResume(identity)
    } else {
      nil
    }
    guard await stillAuthorized(device) else {
      if let identity, let claimID {
        try await registry.finishResumeStart(identity, claimID: claimID, failed: true)
      }
      throw WireError(code: .unauthorized, message: "This device was unpaired.")
    }
    let rawId: String
    do {
      rawId = try await source.start(prepared, targetId: target)
    } catch {
      if let identity, let claimID {
        let failed = TerminalStart.definitelyRejected(error)
        try await registry.finishResumeStart(identity, claimID: claimID, failed: failed)
        if !failed {
          throw WireError(
            code: .refused,
            message: "The terminal did not confirm the resume. Check the inbox before retrying."
          )
        }
      }
      throw error
    }
    if let identity, let claimID {
      try await registry.finishResumeStart(identity, claimID: claimID, failed: false)
    }
    return rawId
  }

  func prepare(
    _ request: StartSessionRequest, conversationId: String?, settings: StartSettings?
  ) async throws -> (any SessionSource, AgentLaunch) {
    // A configured start names a model or a permission mode. With a permission mode alone the agent keeps its own
    // default model; `AgentLaunch` refuses an effort without a model, and a mode the agent does not take.
    if let settings, settings.model == nil, settings.permission == nil {
      throw WireError(code: .notSupported, message: "A configured start requires an available model or mode.")
    }
    var launch = try AgentLaunch(
      cwd: request.place.path,
      agent: request.agent,
      brief: request.brief,
      conversationId: conversationId, settings: settings ?? StartSettings(),
      options: settings == nil ? [] : modelCatalog.options(for: request.agent, fixtures: fixtureMode)
    )
    guard let source = await registry.startSources().first(where: { $0.id == request.sourceId }) else {
      throw WireError(code: .notSupported, message: "That terminal is unavailable. Choose another terminal.")
    }
    if !fixtureMode {
      launch.executable = try modelCatalog.launchExecutable(for: request.agent, configured: settings != nil)
      launch.arguments.removeFirst()
    }
    try await TerminalStart.requireTarget(request.targetId, in: source.startTargets(path: launch.cwd))
    try await checkResume(conversationId, request: request)
    return (source, launch)
  }

  func checkResume(_ id: String?, request: StartSessionRequest) async throws {
    guard let id else { return }
    let folderError = WireError(code: .refused, message: "Choose an existing conversation in its original folder.")
    guard request.place.newBranch == nil else { throw folderError }
    let recentError = WireError(code: .refused, message: "Choose a recent conversation from this folder and agent.")
    if request.agent == .opencode {
      guard OpenCodeRecords.validID(id, prefix: "ses") else { throw folderError }
      guard await conversations(request.place.path).contains(where: { $0.id == id && $0.agent == .opencode }) else {
        throw recentError
      }
      return
    }
    guard let uuid = UUID(uuidString: id) else { throw folderError }
    guard await (try? indexedConversation(uuid, request.agent, request.place.path)) != true else { return }
    guard await conversations(request.place.path)
      .contains(where: { UUID(uuidString: $0.id) == uuid && $0.agent == request.agent }) else { throw recentError }
  }
}

extension SessionRegistry {
  func startSources() -> [any SessionSource] {
    sources
  }
}
