import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct TerminalOwnerTests {
  final class Counter: InteractiveTerminal {
    let count = Mutex(0)
    func input(_ bytes: Data) {
      count.withLock { $0 += bytes.count }
    }

    func screen() async throws -> TerminalGrid {
      throw SourceError.notSupported
    }
  }

  @Test func replacementDetachAndUnsubscribeInvalidateEveryOldTurn() async throws {
    let owners = TerminalOwners()
    let window = UUID(), connection = UUID()
    let selection = TerminalSelection(window: window, pane: UUID(), session: "one", instance: UUID())
    let sibling = TerminalSelection(window: window, pane: UUID(), session: "two", instance: UUID())
    let peer = Counter()
    await owners.open(device: "mac", connection: connection, window: window)
    await #expect(throws: SourceError.self) { try await owners.take(selection, device: "mac") }
    await owners.observe(connection: connection, session: "one", enabled: true)
    await owners.observe(connection: connection, session: "two", enabled: true)
    await #expect(throws: SourceError.self) { try await owners.take(selection, device: "phone") }
    let grant = try await owners.take(selection, device: "mac")
    await #expect(throws: SourceError.self) { try await owners.take(sibling, device: "mac") }
    try await owners.turn(grant, bytes: Data([1]), terminal: peer)
    await owners.observe(connection: connection, session: "one", enabled: false)
    await #expect(throws: SourceError.self) { try await owners.turn(grant, bytes: Data([2]), terminal: peer) }
    let second = try await owners.take(sibling, device: "mac")
    await owners.open(device: "mac", connection: UUID(), window: UUID())
    await #expect(throws: SourceError.self) { try await owners.turn(second, bytes: Data([3]), terminal: peer) }
    await #expect(throws: SourceError.self) { try await owners.take(sibling, device: "mac") }
    #expect(peer.count.withLock { $0 } == 1)
  }

  @Test func emptyTurnsKeepOneIdleGrantForFiveMinutesWithoutWriting() async throws {
    let owners = TerminalOwners()
    let window = UUID(), connection = UUID(), start = ContinuousClock.now
    let selection = TerminalSelection(window: window, pane: UUID(), session: "quiet", instance: UUID())
    let terminal = Counter()
    await owners.open(device: "mac", connection: connection, window: window)
    await owners.observe(connection: connection, session: "quiet", enabled: true)
    let grant = try await owners.take(selection, device: "mac", now: start)
    for second in stride(from: 4, through: 300, by: 4) {
      try await owners.turn(grant, bytes: Data(), terminal: terminal, now: start + .seconds(second))
    }
    await #expect(throws: SourceError.self) {
      try await owners.take(selection, device: "mac", now: start + .seconds(301))
    }
    await #expect(throws: SourceError.stalePrompt) {
      try await owners.turn(grant, bytes: Data([1]), terminal: terminal, now: start + .seconds(305))
    }
    #expect(terminal.count.withLock { $0 } == 0)
  }

  @Test func rateByteAndSlowConsumerLimitsAreIndependent() async throws {
    let owners = TerminalOwners()
    let window = UUID(), connection = UUID()
    let now = ContinuousClock.now
    let selection = TerminalSelection(window: window, pane: UUID(), session: "one", instance: UUID())
    let peer = Counter()
    await owners.open(device: "mac", connection: connection, window: window)
    await owners.observe(connection: connection, session: "one", enabled: true)
    let grant = try await owners.take(selection, device: "mac", now: now)
    await #expect(throws: WireError.self) {
      try await owners.turn(grant, bytes: Data(count: TerminalTurn.inputLimit + 1), terminal: peer, now: now)
    }
    for _ in 0 ..< 120 {
      try await owners.turn(grant, bytes: Data(), terminal: peer, now: now)
    }
    await #expect(throws: WireError.self) { try await owners.turn(grant, bytes: Data([4]), terminal: peer, now: now) }
    await #expect(throws: SourceError.self) {
      try await owners.turn(grant, bytes: Data([5]), terminal: peer, now: now + .seconds(5))
    }
    let next = try await owners.take(selection, device: "mac", now: now + .seconds(5))
    await owners.release(grant)
    try await owners.turn(next, bytes: Data(count: TerminalTurn.inputLimit), terminal: peer, now: now + .seconds(6))
    await owners.release(next)
    #expect(peer.count.withLock { $0 } == TerminalTurn.inputLimit)
  }
}
