import Foundation

/// The first message on /v1/terminal. Every later turn belongs to this immutable selection.
///
/// With `push`, a host that supports it marks every update `push` and changes what an empty turn
/// means: it parks until the screen changes (at most one update per 16 ms, and at least one per
/// second), and the client may send one `wake` turn with input under the parked ticket. A host
/// without push support ignores the field and answers every turn at once, as before.
public struct TerminalSelection: Codable, Equatable, Sendable {
  public let window: UUID
  public let pane: UUID
  public let session: String
  public let instance: UUID
  public let push: Bool?

  public init(window: UUID, pane: UUID, session: String, instance: UUID, push: Bool? = nil) {
    self.window = window
    self.pane = pane
    self.session = session
    self.instance = instance
    self.push = push
  }
}

/// The previous reply supplies a single-use ticket. Empty input requests the current screen.
/// A `wake` turn carries input under the ticket of a parked empty turn (push only).
public struct TerminalTurn: Codable, Sendable {
  public static let inputLimit = 8192
  public let ticket: UUID
  public let input: Data
  public let wake: Bool?

  public init(ticket: UUID, input: Data, wake: Bool? = nil) {
    self.ticket = ticket
    self.input = input
    self.wake = wake
  }
}

public struct TerminalGrid: Codable, Equatable, Sendable {
  public static let byteLimit = 180 * 1024
  public let columns: Int
  public let rows: Int
  public let vt: Data

  public init(columns: Int, rows: Int, vt: Data) {
    self.columns = columns
    self.rows = rows
    self.vt = vt
  }

  public var isSupported: Bool {
    (2 ... 500).contains(columns) && (1 ... 300).contains(rows) && vt.count <= Self.byteLimit
  }
}

/// A nil grid means unchanged. `push` confirms the selection's push mode. `wake` marks the answer to
/// a wake turn; an update without it that arrives after the client woke answers the park and grants no
/// turn, because the host takes the wake as the turn for that update.
public struct TerminalUpdate: Codable, Sendable {
  public let ticket: UUID
  public let grid: TerminalGrid?
  public let push: Bool?
  public let wake: Bool?

  public init(ticket: UUID, grid: TerminalGrid?, push: Bool? = nil, wake: Bool? = nil) {
    self.ticket = ticket
    self.grid = grid
    self.push = push
    self.wake = wake
  }
}

/// Only these short codes may cross the terminal socket as close reasons.
public enum TerminalCloseReason: String, Sendable {
  case busy, expired, rateLimited, unsupported, timeout
}
