import Foundation
import TamokProtocol

/// The client side of a pushed terminal socket (TAM-163). The host holds an empty turn until the
/// screen changes; typing meanwhile sends one wake with the input under the parked ticket.
struct TerminalPushTurns {
  private(set) var parked: UUID?
  private(set) var woken = false

  /// False for a park answer that crossed a wake: the host takes the wake as the turn for it.
  mutating func grantsTurn(_ update: TerminalUpdate) -> Bool {
    parked = nil
    guard woken else { return true }
    guard update.wake == true else { return false }
    woken = false
    return true
  }

  /// The empty turn for `ticket` has been sent.
  mutating func park(_ ticket: UUID) {
    parked = ticket
  }

  /// The wake to send now, taking the queued input, or nil when nothing is parked or queued.
  mutating func wake(with queued: inout Data) -> TerminalTurn? {
    guard let ticket = parked, !queued.isEmpty else { return nil }
    parked = nil
    woken = true
    defer { queued.removeAll(keepingCapacity: true) }
    return TerminalTurn(ticket: ticket, input: queued, wake: true)
  }
}
