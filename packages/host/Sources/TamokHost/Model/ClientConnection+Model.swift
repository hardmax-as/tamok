import Foundation
import TamokProtocol

extension ClientConnection {
  func setModel(requestId: String, sessionId: String, change: ModelChange) async {
    let registry = server.registry
    var acquired = false
    await write(
      requestId: requestId,
      sessionId: sessionId,
      kind: .setModel,
      byteCount: change.value.utf8.count,
      detail: change.field.rawValue
    ) {
      try await registry.beginModelSwitch(sessionId)
      acquired = true
      try await self.performModelSwitch(sessionId: sessionId, change: change)
    }
    // Hold the session reservation until WriteGate has recorded the result and the audit is appended.
    if acquired {
      await registry.endModelSwitch(sessionId)
    }
  }

  private func performModelSwitch(sessionId: String, change: ModelChange) async throws {
    let registry = server.registry
    var session = try await registry.modelSession(sessionId)
    let expectedAgent = session.agent
    // Validate everything before any terminal input, including an interrupt.
    let text = try ModelCommand.text(agent: expectedAgent, change: change)
    guard session.pendingPermission == nil, !session.isPermissionPending else {
      throw WireError(code: .refused, message: "Resolve the pending request before switching model or effort.")
    }
    if session.state == .working, change.interrupt, expectedAgent == "codex" {
      do {
        try await registry.send(key: .escape, sessionID: sessionId)
        await auditInterrupt(sessionId: sessionId, result: nil)
      } catch {
        await auditInterrupt(sessionId: sessionId, result: Self.wireError(error))
        throw error
      }
      try await Self.waitUntilStopped(sessionId, registry: registry, limit: server.config.interruptWait)
      session = try await registry.modelSession(sessionId)
    }
    try ModelCommand.requireReady(session, expectedAgent: expectedAgent)
    let readsScreen = session.capabilities.contains(.readScreen)
    let before = readsScreen ? try await registry.screen(sessionID: sessionId) : nil
    let baseline = before.map { ModelScreen.confirmations($0.vt, agent: expectedAgent) } ?? []
    // Recheck after the screen read; a permission prompt or a new turn may have arrived.
    try await ModelCommand.requireReady(registry.modelSession(sessionId), expectedAgent: expectedAgent)
    try await requirePairedDevice()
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
}
