import Foundation
import TamokProtocol

extension HostServer {
  /// Types one `/model` or `/effort` command into an idle agent and waits for it to confirm. Shared by a tap on the
  /// phone (`ClientFrame.setModel`) and a switch kept for the end of the turn (`ClientFrame.scheduleModelSwitch`).
  /// `session` is a fresh source row for `sessionId`; its agent is the one the command is for.
  func typeModelSwitch(
    sessionId: String,
    change: ModelChange,
    session: SessionSummary,
    afterInterrupt: Bool,
    requirePaired: () async throws -> Void
  ) async throws {
    let expectedAgent = session.agent
    let text = try ModelCommand.text(agent: expectedAgent, change: change)
    try notReady { try ModelCommand.requireReady(session, expectedAgent: expectedAgent) }
    let readsScreen = session.capabilities.contains(.readScreen)
    let before = readsScreen ? try await registry.modelScreen(sessionID: sessionId) : nil
    let baseline = before.map { ModelScreen.confirmations($0.vt, agent: expectedAgent) } ?? []
    // Recheck after the screen read; a permission prompt or a new turn may have arrived.
    let again = try await registry.modelSession(sessionId)
    try notReady { try ModelCommand.requireReady(again, expectedAgent: expectedAgent) }
    do {
      try ModelInputLine.requireEmpty(before?.vt, agent: expectedAgent, sentInput: afterInterrupt)
    } catch let error as WireError where !afterInterrupt && ModelInputLine.isTransient(
      before?.vt,
      agent: expectedAgent
    ) {
      throw ModelSwitchNotReady(refusal: error)
    }
    try await requirePaired()
    if try await registry.setModelDirect(sessionId, change: change) {
      return
    }
    await registry.markModelSent(sessionId, change: change, baseline: baseline)
    // Keep pending even when the adapter throws: it may have delivered part of the write.
    try await registry.send(text: text, sessionID: sessionId)
    let deadline = ContinuousClock.now + .seconds(3)
    repeat {
      await registry.refreshSource(of: sessionId)
      if readsScreen, await registry.session(sessionId)?.model?.pendingChange != nil {
        // Reading the screen also publishes a matching confirmation to the registry.
        _ = try await registry.screen(sessionID: sessionId)
      }
      if let current = await registry.session(sessionId)?.model, current.pendingChange == nil {
        guard change.matches(current) else {
          throw WireError(code: .refused, message: "The agent reported a different setting. Check the terminal.")
        }
        return
      }
      try await Task.sleep(for: .milliseconds(100))
    } while ContinuousClock.now < deadline
    throw WireError(
      code: .needsConfirmation,
      message: "Command sent; waiting for the agent to confirm. Check the terminal or send your "
        + "next message. Further switches are blocked until a new setting is observed."
    )
  }

  /// Readiness refusals (`requireReady`) typed nothing: a tap still sees the `WireError`, a kept switch waits.
  private func notReady(_ check: () throws -> Void) throws {
    do {
      try check()
    } catch let error as WireError where error.code == .refused {
      throw ModelSwitchNotReady(refusal: error)
    }
  }

  /// Lets the registry hand a kept switch back once the turn it waited for has ended.
  func startModelSchedules() async {
    await registry.setModelScheduleRunner { sessionId, entry in
      await applyScheduledModelSwitch(sessionId, entry)
    }
  }

  /// Types the kept plan, model first, each change confirmed before the next, as the device that chose it. Holds the
  /// session's switch reservation for the whole plan, so no other switch lands between its commands. A refusal before
  /// anything was typed that only says "not yet" (the screen still shows the turn) puts it back to waiting.
  func applyScheduledModelSwitch(_ sessionId: String, _ entry: ModelScheduleEntry) async {
    do {
      try await registry.beginModelSwitch(sessionId, forSchedule: true)
    } catch {
      await registry.retryModelSchedule(sessionId)
      return
    }
    var applied: [String] = []
    var outcome: (ScheduledModelSwitch.Status, String?) = (.applied, nil)
    for change in entry.switchState.plan.changes {
      let attempt = await scheduledChange(change, sessionId: sessionId, entry: entry)
      guard let error = attempt.error else {
        applied.append("\(change.field.rawValue) to \(change.value)")
        continue
      }
      if applied.isEmpty, attempt.notReady {
        await registry.endModelSwitch(sessionId)
        await registry.retryModelSchedule(sessionId)
        return
      }
      let done = applied.isEmpty ? "Nothing was switched." : "Switched \(applied.joined(separator: " and ")) only."
      outcome = (.dropped, "\(error.message) \(done)")
      break
    }
    await registry.endModelSwitch(sessionId)
    await registry.finishModelSchedule(sessionId, status: outcome.0, message: outcome.1)
  }

  /// One change of a kept plan. `notReady`: refused before typing because the agent did not look ready yet.
  private func scheduledChange(
    _ change: ModelChange, sessionId: String, entry: ModelScheduleEntry
  ) async -> (error: WireError?, notReady: Bool) {
    func audit(_ result: String) -> AuditEntry {
      AuditEntry(
        time: Date(), deviceId: entry.deviceId, sessionId: String(sessionId.prefix(256)), kind: .setModel,
        byteCount: change.value.utf8.count, result: result, detail: "\(change.field.rawValue) after turn"
      )
    }
    let paired = { [devices] in
      guard await devices.contains(id: entry.deviceId) else {
        throw WireError(code: .unauthorized, message: "The device that chose this switch was unpaired.")
      }
    }
    // The intent is written just before typing, so a "not yet" retry leaves no audit entries.
    var intent = false
    var result: WireError?
    var notReady = false
    do {
      let session = try await registry.modelSession(sessionId)
      guard entry.matches(session) else {
        throw WireError(code: .refused, message: "The agent or conversation in this terminal changed.")
      }
      let check = TerminalInputCheck(registry: registry, session: sessionId)
      try await TerminalInputCheck.$current.withValue(check) {
        try await typeModelSwitch(
          sessionId: sessionId, change: change, session: session, afterInterrupt: false
        ) {
          try await paired()
          try await self.audit.recordIntent(audit(AuditEntry.requested))
          intent = true
        }
      }
    } catch let error as ModelSwitchNotReady {
      result = error.refusal
      notReady = true
    } catch {
      result = ClientConnection.wireError(error)
    }
    guard intent || !notReady else { return (result, true) }
    await self.audit.recordOutcome(audit(result?.code.rawValue ?? "ok"))
    return (result, notReady)
  }
}

/// A switch refused before anything was typed only because the agent did not look ready yet: not idle, or its screen
/// still shows the turn or no composer. A tap reports `refusal`; a kept switch waits and tries again.
struct ModelSwitchNotReady: Error {
  let refusal: WireError
}
