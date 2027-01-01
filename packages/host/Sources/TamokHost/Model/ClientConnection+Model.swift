import Foundation
import TamokProtocol

extension ClientConnection {
  /// `ClientFrame.setModel`, `.scheduleModelSwitch` and `.cancelModelSwitch`: each audited, one `writeResult`.
  func handleModel(_ frame: ClientFrame) async {
    switch frame {
    case let .setModel(requestId, sessionId, change):
      await setModel(requestId: requestId, sessionId: sessionId, change: change)
    case let .scheduleModelSwitch(requestId, sessionId, plan):
      await write(
        requestId: requestId, sessionId: sessionId, kind: .scheduleModelSwitch, byteCount: 0,
        detail: plan.changes.map(\.field.rawValue).joined(separator: ",")
      ) {
        try await self.server.registry.scheduleModelSwitch(sessionId, plan: plan, deviceId: self.deviceId)
      }
    case let .cancelModelSwitch(requestId, sessionId):
      await write(requestId: requestId, sessionId: sessionId, kind: .cancelModelSwitch, byteCount: 0) {
        try await self.server.registry.cancelModelSwitch(sessionId)
      }
    default:
      break
    }
  }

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
    _ = try ModelCommand.text(agent: expectedAgent, change: change)
    guard session.pendingPermission == nil, !session.isPermissionPending else {
      throw WireError(code: .refused, message: "Resolve the pending request before switching model or effort.")
    }
    var interrupted = false
    if session.state == .working, change.interrupt, expectedAgent == "codex" {
      interrupted = try await interruptForSwitch(session, sessionId: sessionId)
      session = try await registry.modelSession(sessionId)
    }
    try await server.typeModelSwitch(
      sessionId: sessionId, change: change, session: session, afterInterrupt: interrupted
    ) { try await self.requirePairedDevice() }
  }

  /// Stops a working Codex turn; false when it ended by itself. The input line is checked first: a refused switch
  /// must not stop the turn either.
  private func interruptForSwitch(_ session: SessionSummary, sessionId: String) async throws -> Bool {
    let screen = try await modelScreen(session, sessionId: sessionId)
    try ModelInputLine.requireEmpty(screen?.vt, agent: session.agent, sentInput: false)
    // Recheck after the screen read: Esc must not answer a new prompt or reach an idle agent.
    await server.registry.refreshSource(of: sessionId)
    let current = try await server.registry.modelSession(sessionId)
    guard current.agent == session.agent, current.state == .working, current.pendingPermission == nil,
          !current.isPermissionPending else { return false }
    do {
      try await server.registry.send(key: .escape, sessionID: sessionId)
      await auditInterrupt(sessionId: sessionId, result: nil)
    } catch {
      await auditInterrupt(sessionId: sessionId, result: Self.wireError(error))
      throw error
    }
    try await Self.waitUntilStopped(sessionId, registry: server.registry, limit: server.config.interruptWait)
    return true
  }

  /// `session` is a fresh source row, which carries the source's own id.
  private func modelScreen(_ session: SessionSummary, sessionId: String) async throws -> ScreenSnapshot? {
    guard session.capabilities.contains(.readScreen) else { return nil }
    return try await server.registry.modelScreen(sessionID: sessionId)
  }
}
