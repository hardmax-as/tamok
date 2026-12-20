import Foundation
import TamokProtocol

protocol InteractiveSource: SessionSource {
  func attach(_ session: String, instance: UUID) async throws -> any InteractiveTerminal
}

protocol InteractiveTerminal: Sendable {
  /// A bounded, nonblocking write to the peer identity verified during selection.
  func input(_ bytes: Data) throws
  func screen() async throws -> TerminalGrid
  /// True when the screen may have changed since the last `screen()`, false when `deadline` passes first.
  /// Cancelling the wait leaves the terminal ready for the next `screen()`.
  func change(until deadline: ContinuousClock.Instant) async throws -> Bool
  /// A fresh, bounded screen read directly on this verified terminal connection before writing input.
  /// Returns `nil` when the caller should fall back to `SessionSource.inputScreen`; `.some(nil)` refuses input.
  func inputScreen() async throws -> String??
  /// Returns and clears the grid captured by the latest `inputScreen()`, if any.
  func consumeCheckedGrid() -> TerminalGrid?
}

extension InteractiveTerminal {
  func change(until deadline: ContinuousClock.Instant) async throws -> Bool {
    try await pollChange(until: deadline)
  }

  func inputScreen() async throws -> String?? {
    nil
  }

  func consumeCheckedGrid() -> TerminalGrid? {
    nil
  }
}

/// Without change notices, report a possible change after each short pause. The caller compares grids.
func pollChange(until deadline: ContinuousClock.Instant) async throws -> Bool {
  let next = min(deadline, .now + .milliseconds(4))
  try await Task.sleep(until: next, clock: .continuous)
  return next < deadline
}

/// Only the paired workspace connection can authorize its companion terminal socket.
actor TerminalOwners {
  struct Window {
    let device: String
    let nonce: UUID
    var sessions: Set<String> = []
  }

  struct Grant {
    let selection: TerminalSelection
    let connection: UUID
    var lastTurn: ContinuousClock.Instant
    var limiter = RateLimiter(limit: 120, window: .seconds(1))
  }

  private var windows: [UUID: Window] = [:]
  private var grants: [UUID: Grant] = [:]

  func open(device: String, connection: UUID, window: UUID) {
    for (id, existing) in windows where existing.device == device {
      close(connection: id)
    }
    windows[connection] = Window(device: device, nonce: window)
  }

  func close(connection: UUID) {
    windows.removeValue(forKey: connection)
    grants = grants.filter { $0.value.connection != connection }
  }

  func observe(connection: UUID, session: String, enabled: Bool) {
    if enabled {
      windows[connection]?.sessions.insert(session)
    } else {
      windows[connection]?.sessions.remove(session)
      grants = grants.filter { $0.value.connection != connection || $0.value.selection.session != session }
    }
  }

  func take(_ selection: TerminalSelection, device: String, now: ContinuousClock.Instant = .now) throws -> UUID {
    grants = grants.filter { now - $0.value.lastTurn < .seconds(5) }
    guard let (connection, _) = windows.first(where: {
      $0.value.device == device && $0.value.nonce == selection.window && $0.value.sessions.contains(selection.session)
    }) else { throw SourceError.stalePrompt }
    guard !grants.values.contains(where: {
      $0.connection == connection || $0.selection.instance == selection.instance
    }) else { throw SourceError.readOnly("Another pane controls terminal input.") }
    let id = UUID()
    grants[id] = Grant(selection: selection, connection: connection, lastTurn: now)
    return id
  }

  func turn(_ id: UUID, bytes: Data, terminal: any InteractiveTerminal, now: ContinuousClock.Instant = .now) throws {
    guard var grant = grants[id], now - grant.lastTurn < .seconds(5) else { throw SourceError.stalePrompt }
    guard bytes.count <= TerminalTurn.inputLimit, grant.limiter.allow("", at: now) else {
      throw WireError(code: .rateLimited, message: "Terminal input limit reached.")
    }
    grant.lastTurn = now
    grants[id] = grant
    if !bytes.isEmpty {
      try TerminalInputCheck.write(bytes, to: terminal)
    }
  }

  func release(_ id: UUID) {
    grants.removeValue(forKey: id)
  }
}
