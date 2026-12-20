import Foundation
import TamokProtocol

protocol TerminalSizeSource: SessionSource {
  func takeSize(sessionID: String) async throws -> any TerminalSizeGrant
}

protocol TerminalSizeGrant: Sendable {
  func resize(columns: Int, rows: Int) async throws
}

enum SizeControlError {
  static let busy = WireError(
    code: .refused,
    message: "Another pane controls the terminal size. Release it there first."
  )
  static let refused = WireError(
    code: .refused,
    message: "Size control refused. Check the paired device and shell opt-in."
  )
  static let expired = WireError(code: .stalePrompt, message: "Size control expired. Take control again.")
}

extension ClientConnection {
  struct PaneGrant {
    let owner: SizeOwner
    let terminal: any TerminalSizeGrant
  }

  func sizeRequest(_ action: SizeAction, owner: SizeOwner, session: String, request: String) async {
    let operation = SizeReceipts.Operation(session: session, owner: owner, action: action)
    let requestId = String(request.prefix(128))
    var number: UInt64?
    let error: WireError?
    do {
      guard sizeEnabled else { throw SizeControlError.refused }
      guard await server.devices.contains(id: deviceId) else {
        grants.removeAll()
        throw WireError(code: .unauthorized, message: "This device was unpaired. Pair it again.")
      }
      guard owner.epoch == id else { throw SizeControlError.expired }
      switch try sizeReceipts.admit(request, operation: operation, active: grants[session]?.owner) {
      case let .replay(previous):
        outbox.yield(.writeResult(requestId: requestId, error: previous))
        return
      case let .perform(sequence): number = sequence
      }
      try await applySize(action, owner: owner, session: session)
      error = nil
    } catch let failure {
      error = Self.wireError(failure)
    }
    if let number {
      sizeReceipts.record(number, operation: operation, error: error)
    }
    await finishWrite(requestId: requestId, sessionId: session, kind: operation.kind, byteCount: 0, result: error)
  }

  private func applySize(_ action: SizeAction, owner: SizeOwner, session: String) async throws {
    switch action {
    case .take:
      try await takeSize(owner, session: session)
    case let .resize(columns, rows):
      guard let grant = grants[session], grant.owner == owner else { throw SizeControlError.expired }
      guard (1 ... 160).contains(columns), (1 ... 64).contains(rows) else {
        throw WireError(code: .refused, message: "Choose 1–160 columns and 1–64 rows.")
      }
      try allowSizeWrite(session)
      do {
        try await grant.terminal.resize(columns: columns, rows: rows)
      } catch {
        grants.removeValue(forKey: session)
        throw error
      }
    case .release:
      guard grants[session]?.owner == owner else { throw SizeControlError.expired }
      grants.removeValue(forKey: session)
    }
  }

  private func takeSize(_ owner: SizeOwner, session: String) async throws {
    guard owner.claim > lastSizeClaim else { throw SizeControlError.expired }
    lastSizeClaim = owner.claim
    guard grants[session] == nil else { throw SizeControlError.busy }
    guard subscriptions[session] != nil else { throw SizeControlError.refused }
    try allowSizeWrite(session)
    let route = try await server.registry.route(for: session, needs: .resize)
    guard let source = route.source as? any TerminalSizeSource else { throw SizeControlError.refused }
    grants[session] = try await PaneGrant(owner: owner, terminal: source.takeSize(sessionID: route.rawID))
  }

  private func allowSizeWrite(_ session: String) throws {
    guard sizeLimiter.allow(session) else {
      throw WireError(code: .rateLimited, message: "Too many size changes. Wait a moment.")
    }
  }
}
