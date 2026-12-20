import Foundation
import TamokProtocol

// MARK: - Matching hooks to sessions

extension SessionRegistry {
  func mergeHooks(
    into next: inout [String: SessionSummary], held: [HeldPermission], unidentifiedWaits: Set<String>
  ) -> (matchedKeys: [String: String], hookLines: [String: String]) {
    var hookLines: [String: String] = [:]
    var matchedKeys: [String: String] = [:]

    var keys = Set(signals.keys)
    keys.formUnion(held.map(\.claudeSessionID))
    for key in keys.sorted() {
      // A remembered wait grants no identity, transcript route, or approval card.
      if unidentifiedWaits.contains(key) {
        continue
      }
      let permission = held.first { $0.claudeSessionID == key }
      let signal = signals[key].flatMap { permission == nil || $0.agent == permission?.agent ? $0 : nil }
      let targetID = hookTarget(key: key, signal: signal, permission: permission, in: &next)
      guard let targetID, var session = next[targetID] else { continue }
      if permission != nil, session.source == Self.hookSourceID {
        continue
      }
      if session.codexConversationScope == nil {
        matchedKeys[targetID] = key
        if session.agentSessionID == nil, UUID(uuidString: key) != nil {
          session.agentSessionID = key
        }
      }
      if let line = hookActivities[key] {
        hookLines[targetID] = line
      }
      if let signal, signal.applies(to: session) {
        session.applyHookState(signal.state)
        session.updatedAt = max(session.updatedAt, signal.at)
      }
      if let permission {
        session.state = .needsYou(reason: permission.request.kind == .question ? .question : .permission)
        session.statusSource = .hook
        session.pendingPermission = permission.request
        session.capabilities.insert(.answerPermission)
        session.updatedAt = max(session.updatedAt, permission.request.askedAt)
      }
      next[targetID] = session
    }
    return (matchedKeys, hookLines)
  }

  func permissionWaits(
    in rows: [String: SessionSummary], previous: [String: String], held: [HeldPermission]
  ) -> [String: String] {
    var waits: [String: String] = [:]
    for row in rows.values {
      guard row.codexConversationScope == nil, row.source != "opencode", row.source != "orca",
            let key = row.agentSessionID ?? previous[row.id] else { continue }
      let signal = signals[key]
      if signal?.state == .needsYou(reason: .permission), signal?.agent.rawValue == row.agent {
        waits[row.id] = key
      } else if held.contains(where: {
        $0.claudeSessionID == key && $0.agent.rawValue == row.agent && $0.request.kind != .question
      }) {
        waits[row.id] = key
      }
    }
    return waits
  }

  /// Prefer the agent's native identity. A cwd can identify an unenriched terminal only when unambiguous.
  func match(
    agent: AgentKind,
    agentSessionID: String,
    zmxSession: String?,
    cwd: String?,
    heldPermission: Bool = false,
    in sessions: [String: SessionSummary]
  ) -> String? {
    let rows = sessions.values.filter {
      // Pi, Orca and OpenCode report their own status and handle their own approvals.
      guard $0.agent.lowercased() != "pi", $0.codexConversationScope == nil,
            $0.source != "opencode", $0.source != "orca", $0.source != Self.hookSourceID else { return false }
      // A keeper directory name and its inherited app label cannot identify a hook origin. The native session id
      // the host found itself, in the process tree under the keeper, can (TAM-144).
      if heldPermission || $0.source == KeeperSource.sourceID {
        return $0.agent == agent.rawValue && $0.agentSessionID == agentSessionID
      }
      guard agent == .codex else { return true }
      return $0.agent == agent.rawValue && ($0.agentSessionID == nil || $0.agentSessionID == agentSessionID)
    }
    let native = rows.filter { $0.agent == agent.rawValue && $0.agentSessionID == agentSessionID }
    if native.count == 1 {
      return native[0].id
    }
    guard !heldPermission else { return nil }
    if native.isEmpty, agent == .codex {
      let scanned = sessions.values.filter {
        $0.codexConversationScope != nil && routes[$0.id]?.codexHookThreadID == agentSessionID
      }
      if scanned.count == 1 {
        return scanned[0].id
      }
    }
    let candidates = native.isEmpty ? rows : native
    if let row = candidates.first(where: { $0.id == agentSessionID || routes[$0.id]?.rawID == agentSessionID }) {
      return row.id
    }
    if let zmxSession, let row = candidates.first(where: {
      ($0.id == "zmx:" + zmxSession || $0.id.hasPrefix("zmx:" + zmxSession + "~") || routes[$0.id]?.rawID == zmxSession)
        && (agent != .codex || $0.source == "zmx")
    }) {
      return row.id
    }
    guard let cwd else { return nil }
    let directory = CodexEnricher.normalize(cwd)
    let matching = candidates.filter { row in
      let sameAgent = agent == .claude ? row.agent.lowercased().contains("claude") : row.agent == agent.rawValue
      return sameAgent && row.cwd.map(CodexEnricher.normalize) == directory
        && (row.agentSessionID == nil || row.agentSessionID == agentSessionID)
    }
    return matching.count == 1 ? matching[0].id : nil
  }

  /// The row a hook key updates, or a row made from the hook alone.
  func hookTarget(
    key: String, signal: HookSignal?, permission: HeldPermission?, in next: inout [String: SessionSummary]
  ) -> String? {
    if let permission, next.values.contains(where: {
      $0.source == "orca" && $0.agent == permission.agent.rawValue && $0.agentSessionID == key
    }) {
      return nil
    }
    let agent = permission?.agent ?? signal?.agent ?? .claude
    let cwd = permission?.cwd ?? signal?.cwd
    if let matched = match(
      agent: agent, agentSessionID: key, zmxSession: permission?.zmxSession ?? signal?.zmxSession,
      cwd: cwd, heldPermission: permission != nil, in: next
    ) {
      return matched
    }
    // Never create a duplicate `hook:<key>` row for non-permission signals when live non-hook row(s) already
    // represent `(agent, key)` — e.g. two resumed keeper tabs sharing one native session ID, or Orca/OpenCode.
    if permission == nil {
      let liveOwners = next.values.filter {
        $0.source != Self.hookSourceID && $0.agent == agent.rawValue && $0.agentSessionID == key
      }
      if !liveOwners.isEmpty {
        let eligible = liveOwners.filter {
          $0.agent.lowercased() != "pi" && $0.codexConversationScope == nil
            && $0.source != "opencode" && $0.source != "orca"
        }
        let active = eligible.filter {
          switch $0.state {
          case .working, .needsYou: true
          case .idle, .done, .failed, .unknown: false
          }
        }
        return active.count == 1 ? active[0].id : nil
      }
    }
    return syntheticSession(key: key, signal: signal, permission: permission, cwd: cwd, into: &next)
  }

  /// A session made from hooks alone, so a prompt reaches the phone before any adapter knows the session.
  func syntheticSession(
    key: String,
    signal: HookSignal?,
    permission: HeldPermission?,
    cwd: String?,
    into sessions: inout [String: SessionSummary]
  ) -> String? {
    if permission == nil, signal?.state == .done {
      return nil
    }
    let id = Self.hookSourceID + ":" + key
    let agent = permission?.agent ?? signal?.agent ?? .claude
    let title = cwd
      .flatMap { $0.split(separator: "/").last.map(String.init) } ??
      (agent == .codex ? "Codex session" : "Claude session")
    let state: SessionState = permission.map {
      .needsYou(reason: $0.request.kind == .question ? .question : .permission)
    } ?? signal?.state ?? .unknown
    let hint: String? = switch state {
    case .needsYou(reason: .permission), .needsYou(reason: .question):
      sources.contains { $0.id == "orca" } ? OrcaSource.refusal : "Answer in the terminal."
    default: nil
    }
    sessions[id] = SessionSummary(
      id: id,
      title: WireLimits.truncate(title, to: WireLimits.maxPreviewCharacters),
      agent: agent.rawValue,
      source: Self.hookSourceID,
      cwd: cwd,
      state: state,
      statusSource: .hook,
      updatedAt: permission?.request.askedAt ?? signal?.at ?? now(), preview: hint
    )
    return id
  }
}

extension HookSignal {
  func applies(to session: SessionSummary) -> Bool {
    if at >= session.updatedAt || session.source == SessionRegistry.hookSourceID {
      return true
    }
    // A discovery timestamp alone cannot resolve a permission wait reported by this native session.
    if state == .needsYou(reason: .permission), session.agentSessionID == agentSessionID {
      return true
    }
    // A poll of a terminal with no rollout can be newer than the hook without reporting a transition.
    return agent == .codex && session.statusSource == .heuristic && [.unknown, .working, .idle].contains(session.state)
  }
}

extension SessionRegistry {
  func checkScreenEvidence(_ next: inout [String: SessionSummary], keys: [String: String]) {
    for (id, row) in next {
      guard let prompt = row.pendingPermission,
            prompt.tool == ScreenDialog.toolName || prompt.id.hasPrefix("screen-")
      else {
        unverifiedScreen[id] = nil
        continue
      }
      if let previous = merged[id]?.pendingPermission, previous.id.hasPrefix("hook-"), previous.requiresMacReview {
        unverifiedScreen[id] = prompt.id
      }
      if unverifiedScreen[id] == prompt.id || keys[id].flatMap({ signals[$0]?.expiredApproval }) == true {
        next[id]?.pendingPermission?.tool = ScreenDialog.toolName
        next[id]?.pendingPermission?.evidenceComplete = false
        next[id]?.pendingPermission?.pages = nil
        if next[id]?.capabilities.contains(.sendText) != true {
          next[id]?.capabilities.remove(.answerPermission)
        }
      }
    }
    unverifiedScreen = unverifiedScreen.filter { next[$0.key] != nil }
  }
}
