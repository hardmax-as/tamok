import Foundation

/// A phone reports until it leaves the conversation. Workspace renews its focused terminal every ten seconds.
public actor SessionPresence {
  private struct DesktopLease {
    let connection: UUID
    let session: String
    let expires: ContinuousClock.Instant
  }

  private var viewing: [UUID: String] = [:]
  private var desktops: [String: DesktopLease] = [:]
  private let now: @Sendable () -> ContinuousClock.Instant

  public init(now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
    self.now = now
  }

  func report(device: String, connection: UUID, sessionID: String?, focusedTerminal: String?) {
    if let focusedTerminal, !focusedTerminal.isEmpty, focusedTerminal.utf8.count <= 512, sessionID == nil {
      viewing[connection] = nil
      desktops[device] = DesktopLease(connection: connection, session: focusedTerminal, expires: now() + .seconds(20))
    } else {
      if desktops[device]?.connection == connection {
        desktops[device] = nil
      }
      set(connection: connection, sessionID: focusedTerminal == nil ? sessionID.map { String($0.prefix(512)) } : nil)
    }
  }

  public func set(connection: UUID, sessionID: String?) {
    viewing[connection] = sessionID
  }

  public func remove(connection: UUID) {
    viewing.removeValue(forKey: connection)
    desktops = desktops.filter { $0.value.connection != connection }
  }

  public func isViewed(_ sessionID: String) -> Bool {
    let instant = now()
    return viewing.values.contains(sessionID) || desktops.values.contains { lease in
      lease.session == sessionID && instant < lease.expires
    }
  }
}
