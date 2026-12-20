import Foundation
import TamokProtocol
@testable import TamokWorkspace
import Testing

@Suite(.timeLimit(.minutes(5)))
struct TerminalPushTurnsTests {
  private func update(wake: Bool? = nil) -> TerminalUpdate {
    TerminalUpdate(ticket: UUID(), grid: nil, push: true, wake: wake)
  }

  @Test func typingWakesAParkOnceWithEverythingQueued() throws {
    var turns = TerminalPushTurns()
    var queued = Data("ab".utf8)
    let unparked = turns.wake(with: &queued)
    #expect(unparked == nil) // Nothing parked: the next turn carries it.
    let ticket = UUID()
    turns.park(ticket)
    let woken = turns.wake(with: &queued)
    let wake = try #require(woken)
    #expect(wake.ticket == ticket && wake.wake == true && wake.input == Data("ab".utf8) && queued.isEmpty)
    queued = Data("c".utf8)
    let second = turns.wake(with: &queued)
    #expect(second == nil && queued == Data("c".utf8))
    let granted = turns.grantsTurn(update(wake: true))
    #expect(granted)
    let afterAnswer = turns.wake(with: &queued)
    #expect(afterAnswer == nil) // Not parked until the next empty turn is sent.
  }

  @Test func aParkAnswerThatCrossesTheWakeGrantsNoTurn() {
    var turns = TerminalPushTurns()
    var queued = Data("x".utf8)
    turns.park(UUID())
    let wake = turns.wake(with: &queued)
    #expect(wake != nil)
    let parkAnswer = turns.grantsTurn(update())
    let wakeAnswer = turns.grantsTurn(update(wake: true))
    let next = turns.grantsTurn(update())
    #expect(!parkAnswer && wakeAnswer && next)
  }

  @Test func anAnsweredParkCannotBeWoken() {
    var turns = TerminalPushTurns()
    var queued = Data("y".utf8)
    turns.park(UUID())
    let granted = turns.grantsTurn(update())
    let wake = turns.wake(with: &queued)
    #expect(granted && wake == nil && queued == Data("y".utf8))
  }
}
