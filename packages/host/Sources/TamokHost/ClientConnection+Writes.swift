import Foundation
import TamokProtocol

extension ClientConnection {
  /// Runs one write: idempotency, rate limit, the write itself, audit, and exactly one `writeResult`.
  func write(
    requestId: String,
    sessionId: String,
    kind: AuditEntry.Kind,
    byteCount: Int,
    detail: String? = nil,
    perform: () async throws -> Void
  ) async {
    let requestId = String(requestId.prefix(128))
    let result: WireError?
    switch await server.gate.admit(deviceId: deviceId, requestId: requestId, sessionId: sessionId) {
    case let .duplicate(previous):
      outbox.yield(.writeResult(requestId: requestId, error: previous))
      return
    case .rateLimited:
      result = WireError(code: .rateLimited, message: "At most 5 writes per 10 seconds per session")
    case .proceed:
      do {
        try await requirePairedDevice()
        try await server.audit.recordIntent(auditEntry(sessionId, kind, byteCount, detail, result: nil))
        let check = TerminalInputCheck(registry: server.registry, session: sessionId)
        try await TerminalInputCheck.$current.withValue(check) { try await perform() }
        result = nil
      } catch {
        result = Self.wireError(error)
      }
      await server.gate.record(deviceId: deviceId, requestId: requestId, result: result)
    }
    await finishWrite(
      requestId: requestId,
      sessionId: sessionId,
      kind: kind,
      byteCount: byteCount,
      detail: detail,
      result: result
    )
  }

  func requirePairedDevice() async throws {
    try Task.checkCancellation()
    guard await server.devices.contains(id: deviceId) else {
      throw WireError(code: .unauthorized, message: "This device was unpaired")
    }
  }

  func finishWrite(
    requestId: String,
    sessionId: String,
    kind: AuditEntry.Kind,
    byteCount: Int,
    detail: String? = nil,
    result: WireError?
  ) async {
    await server.audit.recordOutcome(auditEntry(sessionId, kind, byteCount, detail, result: result))
    outbox.yield(.writeResult(requestId: requestId, error: result))
  }

  func auditEntry(
    _ sessionId: String, _ kind: AuditEntry.Kind, _ byteCount: Int, _ detail: String?, result: WireError?
  ) -> AuditEntry {
    AuditEntry(
      time: Date(),
      deviceId: deviceId,
      sessionId: String(sessionId.prefix(256)),
      kind: kind,
      byteCount: byteCount,
      result: result?.code.rawValue ?? "ok",
      detail: detail
    )
  }
}
