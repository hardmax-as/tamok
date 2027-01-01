import Foundation
import TamokProtocol

/// The settings passed to one newly launched agent, before it publishes its own model.
struct LaunchedSessionModel: Sendable {
  let agent: String
  var conversation: String?
  let terminal: UUID?
  let model: SessionModel

  func belongs(to session: SessionSummary) -> Bool {
    agent == session.agent && (terminal == nil || terminal == session.terminalInstance)
      && (conversation == nil || conversation == session.agentSessionID)
  }
}

struct PendingModelSwitch: Sendable {
  var change: ModelChange
  var sentAt: Date
  var baseline: [SessionModel]
  var previous: SessionModel?
}

extension SessionRegistry {
  public func screen(sessionID: String) async throws -> ScreenSnapshot? {
    let route = try route(for: sessionID, needs: .readScreen)
    guard var snapshot = try await route.source.screen(sessionID: route.rawID) else { return nil }
    snapshot.sessionId = sessionID
    if modelPending[sessionID] != nil {
      _ = await confirmModelScreen(sessionID, vt: snapshot.vt)
    }
    return snapshot
  }

  /// The styled screen a switch checks before typing. Never a frame from before this call.
  func modelScreen(sessionID: String) async throws -> ScreenSnapshot? {
    let route = try route(for: sessionID, needs: .readScreen)
    return try await route.source.freshScreen(sessionID: route.rawID)
  }

  /// One switch at a time across every connection, including reconnects and other paired phones.
  func beginModelSwitch(_ id: String, forSchedule: Bool = false) throws {
    // A kept switch being typed holds the session for its whole plan; a tap waits for it.
    let scheduled = !forSchedule && modelSchedules.entries[id]?.switchState.status == .applying
    guard !modelBusy.contains(id), modelPending[id] == nil, !scheduled else {
      throw WireError(
        code: .refused,
        message: "The previous switch is still awaiting confirmation. Check the terminal or send "
          + "your next message before switching again."
      )
    }
    modelBusy.insert(id)
  }

  func endModelSwitch(_ id: String) {
    modelBusy.remove(id)
  }

  /// Switches a session's model directly via a structured source API (such as OpenCode V2 `/api/session/{id}/model`).
  /// Returns `false` for terminal-backed sources that switch via slash commands.
  func setModelDirect(_ id: String, change: ModelChange) async throws -> Bool {
    let route = try route(for: id, needs: .sendText)
    guard let direct = route.source as? any DirectModelSwitchSource else { return false }
    try await direct.setModel(sessionID: route.rawID, change: change)
    modelConfirmed[id] = SessionModel(name: change.value, observedAt: now())
    modelPending.removeValue(forKey: id)
    await refresh(sourceID: route.source.id)
    return true
  }

  /// Read the source afresh. A failed read must never authorize a write using stale idle state.
  func modelSession(_ id: String) async throws -> SessionSummary {
    let route = try route(for: id, needs: .sendText)
    // Fresh process identities too: whether background shells explain a `working` status comes from the agent's own
    // state file, which changes the moment a new turn starts.
    let rows = try await FreshIdentities.$required.withValue(true) { try await route.source.discover() }
    guard var fresh = rows.first(where: { $0.id == route.rawID }) else {
      throw SourceError.unknownSession(id)
    }
    if let merged = merged[id] {
      if merged.state != .idle, merged.state != .needsYou(reason: .input) {
        fresh.state = merged.state
      }
      fresh.pendingPermission = merged.pendingPermission ?? fresh.pendingPermission
    }
    return fresh
  }

  func markModelSent(_ id: String, change: ModelChange, baseline: [SessionModel]) async {
    modelPending[id] = PendingModelSwitch(
      change: change,
      sentAt: now(),
      baseline: baseline,
      previous: merged[id]?.model
    )
    await recompute()
  }

  func confirmModelScreen(_ id: String, vt: String) async -> Bool {
    guard let pending = modelPending[id],
          let agent = merged[id]?.agent,
          var observed = ModelScreen.confirmations(vt, agent: agent).last,
          !pending.baseline.contains(observed), pending.change.matches(observed) else { return false }
    if observed.name == nil, pending.change.field == .effort {
      observed.name = pending.previous?.name
    }
    observed.observedAt = now()
    modelConfirmed[id] = observed
    modelPending.removeValue(forKey: id)
    await recompute()
    return true
  }

  func recordClaudeStartModel(_ name: String?, conversation: String) {
    claudeStartModels[conversation] = name.map { SessionModel(name: $0, observedAt: now()) }
  }

  private func applyClaudeStartModels(to sessions: inout [String: SessionSummary]) {
    guard !claudeStartModels.isEmpty else { return }
    let cutoff = now().addingTimeInterval(-Self.hookSessionLifetime)
    claudeStartModels = claudeStartModels.filter { ($0.value.observedAt ?? .distantPast) > cutoff }
    for (id, session) in sessions where session.agent == "claude" {
      guard let conversation = session.agentSessionID, let start = claudeStartModels[conversation] else { continue }
      if let observed = session.model?.observedAt, observed >= (start.observedAt ?? .distantPast) {
        claudeStartModels[conversation] = nil
      } else {
        sessions[id]?.model = start
      }
    }
  }

  func rememberLaunchModel(_ settings: StartSettings, agent: StartAgent, session: SessionSummary) async {
    // tmux binds settings to the pane PID returned by new-window, even before the agent is visible.
    guard !(routes[session.id]?.source is TmuxSource),
          let name = settings.model, session.agent == agent.rawValue, session.model == nil,
          session.agentSessionID != nil || session.terminalInstance != nil else { return }
    launchModels[session.id] = LaunchedSessionModel(
      agent: session.agent, conversation: session.agentSessionID, terminal: session.terminalInstance,
      model: SessionModel(name: name, effort: settings.effort)
    )
    await recompute()
  }

  private func applyLaunchModels(to sessions: inout [String: SessionSummary]) {
    for (id, launch) in launchModels {
      guard let session = sessions[id], session.model == nil, launch.belongs(to: session) else {
        launchModels.removeValue(forKey: id)
        continue
      }
      if launch.conversation == nil, let conversation = session.agentSessionID {
        launchModels[id]?.conversation = conversation
      }
      sessions[id]?.model = launch.model
    }
  }

  /// Called on every normal refresh. New transcript observations supersede screen confirmations.
  func decorateModels(_ sessions: inout [String: SessionSummary]) {
    modelPending = modelPending.filter { sessions[$0.key] != nil }
    modelConfirmed = modelConfirmed.filter { sessions[$0.key] != nil }
    for (id, var session) in sessions {
      if let previous = merged[id],
         previous.agent != session.agent
         || (previous.agentSessionID != nil && session.agentSessionID != nil
           && previous.agentSessionID != session.agentSessionID)
      {
        modelPending.removeValue(forKey: id)
        modelConfirmed.removeValue(forKey: id)
      }
      if let confirmed = modelConfirmed[id] {
        if let observedAt = session.model?.observedAt, observedAt > (confirmed.observedAt ?? .distantPast) {
          modelConfirmed.removeValue(forKey: id)
        } else {
          session.model = confirmed
        }
      }
      if let pending = modelPending[id] {
        // A newly recorded turn confirms the effective settings, including an agent rejecting the choice.
        let recorded = pending.change.field == .model ? session.model?.name : session.model?.effort
        if recorded != nil, let observedAt = session.model?.observedAt, observedAt > pending.sentAt,
           session.model != pending.previous
        {
          modelPending.removeValue(forKey: id)
        } else {
          if session.model == nil {
            session.model = SessionModel()
          }
          session.model?.pendingChange = pending.change
        }
      }
      sessions[id] = session
    }
    applyClaudeStartModels(to: &sessions)
    applyLaunchModels(to: &sessions)
    for (id, var session) in sessions {
      if ModelCommand.canSwitchLive(session, sourceState: modelSourceStates[id]) {
        session.capabilities.insert(.switchModel)
      } else {
        session.capabilities.remove(.switchModel)
      }
      if ModelCommand.canSchedule(session) {
        session.capabilities.insert(.scheduleModelSwitch)
      } else {
        session.capabilities.remove(.scheduleModelSwitch)
      }
      sessions[id] = session
    }
    decorateModelSchedules(&sessions)
  }
}
