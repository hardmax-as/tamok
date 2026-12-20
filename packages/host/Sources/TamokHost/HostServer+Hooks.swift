import Dispatch
import Foundation
import Hummingbird
import TamokProtocol

extension HostServer {
  #if canImport(Darwin)
    /// Hook requests run on their own serial queue, not on Swift's shared cooperative pool (TAM-159). An agent's
    /// permission prompt and screen wait for the hook's reply, so the reply must not queue behind blocking work
    /// elsewhere in the process. A serial queue gets a thread even when the width-limited dispatch pool is busy.
    static let hookExecutor = DispatchSerialQueue(label: "tamok.hooks", qos: .userInitiated)
  #endif

  /// Runs the client server and the hook server side by side until either ends or the task is cancelled.
  static func run(_ app: some ApplicationProtocol, besideHooks hooks: some ApplicationProtocol) async throws {
    try await withThrowingTaskGroup { group in
      group.addTask {
        #if canImport(Darwin)
          // Hummingbird handles each connection in a child task of `run()`, so every hook handler inherits this
          // preference, and the default actors it calls run there while they are idle (SE-0417).
          try await withTaskExecutorPreference(hookExecutor) { try await hooks.run() }
        #else
          try await hooks.run()
        #endif
      }
      group.addTask { try await app.run() }
      try await group.next()
      group.cancelAll()
    }
  }

  func hookRouter() -> Router<TamokRequestContext> {
    let router = Router(context: TamokRequestContext.self)
    router.post("/hooks/claude/permission-request") { request, context -> Response in
      try await permissionHook(request, context)
    }
    router.post("/hooks/claude/event") { request, context -> Response in
      try await eventHook(request, context)
    }
    router.post("/hooks/codex/permission-request") { request, context -> Response in
      try await permissionHook(request, context, agent: .codex)
    }
    router.post("/hooks/codex/event") { request, context -> Response in
      try await eventHook(request, context, agent: .codex)
    }
    addLocalCommandRoutes(to: router)
    addAutomationHookRoutes(to: router)
    return router
  }

  func checkLocalHook(_ request: Request, _ context: TamokRequestContext) async throws {
    guard try await context.trustedHookPeer(),
          !HeaderNames.proxied.contains(where: { request.headers[$0] != nil }),
          request.headers[HeaderNames.origin] == nil
    else { throw HTTPError(.forbidden) }
  }

  /// A phone can answer when a client is connected, or when push can bring one in.
  func phoneCanAnswer() async -> Bool {
    if config.holdHooksWhenUnreachable {
      return true
    }
    let clients = await liveClients.count
    if clients > 0 {
      return true
    }
    guard await settings?.live.pushEnabled ?? config.pushEnabled else {
      return false
    }
    let targets = await devices.pushTargets(includePreview: false)
    return !targets.isEmpty
  }
}

extension HostServer {
  func permissionHook(
    _ request: Request,
    _ context: TamokRequestContext,
    agent: AgentKind = .claude
  ) async throws -> Response {
    try await checkLocalHook(request, context)
    guard let buffer = try? await request.body.collect(upTo: HookLimits.maxBodyBytes),
          let hook = try? ClaudePermissionHook.parse(Data(buffer.readableBytesView))
    else { return Response(status: .ok) }
    let zmx = request.headers[HeaderNames.zmxSession]
    guard await phoneCanAnswer() else {
      // Nobody can answer from a phone: show the session as needing you and let the terminal prompt
      // proceed at once.
      await registry.record(HookSignal(
        agentSessionID: hook.sessionID,
        agent: agent,
        zmxSession: zmx,
        cwd: hook.cwd,
        state: .needsYou(reason: .permission),
        at: Date()
      ))
      return Response(status: .ok)
    }
    let rawPayload = Data(buffer.readableBytesView)
    let review = HookApproval(hook: hook, agent: agent, payload: rawPayload, now: Date())
    let outcome = await broker.hold(hook, zmxSession: zmx, agent: agent, payload: rawPayload)
    let state: SessionState? = switch outcome {
    case .decided: .working
    // Nobody answered on the phone; the prompt is still open at the Mac.
    case .timedOut: .needsYou(reason: .permission)
    case .cleared, .shutDown, .cancelled: nil
    }
    if let state {
      var signal = HookSignal(
        agentSessionID: hook.sessionID,
        agent: agent,
        zmxSession: zmx,
        cwd: hook.cwd,
        state: state,
        at: Date()
      )
      signal.expiredApproval = outcome == .timedOut && review.request.requiresMacReview
      await registry.record(signal)
    }
    let body = outcome.responseBody
    return body.isEmpty ? Response(status: .ok) : Self.json(body)
  }
}

extension HostServer {
  /// Other hook events: status signals, and clearing holds the user answered at the Mac. Always 200, empty.
  func eventHook(
    _ request: Request,
    _ context: TamokRequestContext,
    agent: AgentKind = .claude
  ) async throws -> Response {
    try await checkLocalHook(request, context)
    guard let buffer = try? await request.body.collect(upTo: HookLimits.maxBodyBytes),
          let event = try? ClaudeHookEvent.parse(Data(buffer.readableBytesView))
    else { return Response(status: .ok) }
    await broker.clear(claudeSessionID: event.sessionID, scope: event.clears, agent: agent)
    let subagentsChanged = await registry.noteSubagents(event, at: Date())
    // MessageDisplay holds Claude Code's screen until this answers: store the batch and answer at once, with no
    // `displayContent`, so the text on the Mac is never changed (TAM-44).
    switch event.kind {
    case let .messageDisplay(batch):
      await registry.recordStreaming(batch, agentSessionID: event.sessionID, at: Date())
    case .sessionEnd, .sessionStart:
      await registry.clearStreaming(agentSessionID: event.sessionID)
      if agent == .claude, event.root {
        await registry.recordClaudeStartModel(event.sessionStartModel, conversation: event.sessionID)
      }
    default:
      break
    }
    if let state = event.state {
      let zmx = request.headers[HeaderNames.zmxSession]
      await registry.record(HookSignal(
        agentSessionID: event.sessionID,
        agent: agent,
        zmxSession: zmx,
        cwd: event.cwd,
        state: state,
        at: Date(),
        atInputPrompt: event.atInputPrompt,
        activity: event.activity
      ))
    } else if subagentsChanged {
      await registry.recompute()
    }
    return Response(status: .ok)
  }
}
