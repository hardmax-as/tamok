import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

final class TurnLog: Sendable {
  private let turns = Mutex([TerminalTurn]())

  func append(_ turn: TerminalTurn) {
    turns.withLock { $0.append(turn) }
  }

  var all: [TerminalTurn] {
    turns.withLock(\.self)
  }
}

struct PushScreenState {
  var version: UInt8 = 0
  var noticed = false
  var checkedGrid: TerminalGrid?
  var snapshots: [ContinuousClock.Instant] = []
  var typed = Data()
}

/// The pushed terminal exchange (TAM-163) against a terminal that notices its own changes.
@Suite(.timeLimit(.minutes(5)))
struct TerminalPushTests {
  final class Screen: InteractiveTerminal {
    let state = Mutex(PushScreenState())
    let echoes: Bool

    init(echoes: Bool = true) {
      self.echoes = echoes
    }

    func set(_ version: UInt8) {
      state.withLock {
        $0.version = version
        $0.noticed = true
      }
    }

    func input(_ bytes: Data) {
      state.withLock {
        $0.typed.append(bytes)
        if echoes {
          $0.version &+= 1
          $0.noticed = true
        }
      }
    }

    func screen() async throws -> TerminalGrid {
      state.withLock {
        $0.noticed = false
        $0.checkedGrid = nil
        $0.snapshots.append(.now)
        return Self.grid($0.version)
      }
    }

    func recordCheckedGrid(_ version: UInt8) {
      state.withLock {
        $0.version = version
        $0.noticed = false
        $0.checkedGrid = Self.grid(version)
      }
    }

    func consumeCheckedGrid() -> TerminalGrid? {
      state.withLock { current in
        defer { current.checkedGrid = nil }
        return current.checkedGrid
      }
    }

    func change(until deadline: ContinuousClock.Instant) async throws -> Bool {
      while !state.withLock(\.noticed) {
        guard ContinuousClock.now < deadline else { return false }
        try await Task.sleep(for: .milliseconds(1))
      }
      return true
    }

    static func grid(_ version: UInt8) -> TerminalGrid {
      TerminalGrid(columns: 80, rows: 24, vt: Data([version]))
    }
  }

  /// Drives one pushed exchange like a client: each update arrives on `updates`, each turn goes to the inbox.
  struct Client {
    let screen: Screen
    let inbox = TerminalInbox()
    let checks = TurnLog()
    let updates: AsyncStream<TerminalUpdate>
    let run: Task<Void, any Error>
    private var iterator: AsyncStream<TerminalUpdate>.Iterator

    init(_ screen: Screen = Screen(), park: Duration = .milliseconds(300)) {
      self.screen = screen
      let (updates, continuation) = AsyncStream.makeStream(of: TerminalUpdate.self)
      self.updates = updates
      iterator = updates.makeAsyncIterator()
      let push = TerminalPush(
        terminal: screen,
        inbox: inbox,
        check: { [checks] turn in
          checks.append(turn)
          if !turn.input.isEmpty {
            screen.input(turn.input)
          }
        },
        send: { continuation.yield($0) },
        timing: TerminalPush.Timing(park: park)
      )
      run = Task {
        defer { continuation.finish() }
        try await push.run()
      }
    }

    mutating func next() async throws -> TerminalUpdate {
      try #require(await iterator.next())
    }

    func turn(_ ticket: UUID, _ input: String = "", wake: Bool? = nil) async {
      await inbox.deliver(TerminalTurn(ticket: ticket, input: Data(input.utf8), wake: wake))
    }

    func stop() {
      run.cancel()
    }
  }

  @Test func theFirstUpdateConfirmsPushAndAnInputTurnAnswersWithItsEcho() async throws {
    var client = Client(park: .seconds(5))
    defer { client.stop() }
    let first = try await client.next()
    #expect(first.push == true && first.grid == Screen.grid(0) && first.wake == nil)
    let sent = ContinuousClock.now
    await client.turn(first.ticket, "a")
    let echo = try await client.next()
    #expect(echo.grid == Screen.grid(1) && echo.push == true)
    #expect(sent.duration(to: .now) < .seconds(2))
    #expect(client.screen.state.withLock(\.typed) == Data("a".utf8))
  }

  @Test func aParkedTurnIsAnsweredWhenTheScreenChanges() async throws {
    var client = Client(park: .seconds(5))
    defer { client.stop() }
    let first = try await client.next()
    await client.turn(first.ticket)
    try await Task.sleep(for: .milliseconds(80))
    let changed = ContinuousClock.now
    client.screen.set(9)
    let update = try await client.next()
    #expect(update.grid == Screen.grid(9) && update.wake == nil)
    #expect(changed.duration(to: .now) < .seconds(2))
    // Every turn, including the park, passed the checks once.
    #expect(client.checks.all.count == 2)
  }

  @Test func aQuietParkIsAnsweredUnchangedAtItsLimit() async throws {
    var client = Client(park: .milliseconds(200))
    defer { client.stop() }
    let first = try await client.next()
    let parked = ContinuousClock.now
    await client.turn(first.ticket)
    let update = try await client.next()
    let waited = parked.duration(to: .now)
    #expect(update.grid == nil && waited >= .milliseconds(200) && waited < .seconds(4))
  }

  @Test func aFloodCostsAtMostOneSnapshotPerRefresh() async throws {
    var client = Client(park: .seconds(5))
    defer { client.stop() }
    var update = try await client.next()
    let flood = Task { [screen = client.screen] in
      for version in UInt8(1) ... 200 {
        screen.set(version)
        try await Task.sleep(for: .milliseconds(1))
      }
    }
    var answers = 0
    while update.grid != Screen.grid(200) {
      await client.turn(update.ticket)
      update = try await client.next()
      answers += 1
    }
    try await flood.value
    let snapshots = client.screen.state.withLock(\.snapshots).dropFirst()
    let gaps = zip(snapshots, snapshots.dropFirst()).map { $0.duration(to: $1) }
    #expect(gaps.allSatisfy { $0 >= .milliseconds(15) }, "\(gaps)")
    #expect(answers < 100, "200 changes took \(answers) updates")
  }

  @Test func aSlowClientHoldsOneUpdateAndGetsTheLatestScreen() async throws {
    var client = Client(park: .seconds(5))
    defer { client.stop() }
    let first = try await client.next()
    await client.turn(first.ticket)
    client.screen.set(1)
    let answered = try await client.next()
    #expect(answered.grid == Screen.grid(1))
    // The client takes its time. Nothing more is sent, and the changes meanwhile coalesce.
    for version in UInt8(2) ... 50 {
      client.screen.set(version)
      try await Task.sleep(for: .milliseconds(2))
    }
    let snapshots = client.screen.state.withLock(\.snapshots.count)
    await client.turn(answered.ticket)
    let latest = try await client.next()
    #expect(latest.grid == Screen.grid(50))
    #expect(client.screen.state.withLock(\.snapshots.count) == snapshots + 1)
  }

  @Test func aWakeAnswersAParkWithItsInputAtOnce() async throws {
    var client = Client(park: .seconds(5))
    defer { client.stop() }
    let first = try await client.next()
    await client.turn(first.ticket)
    try await Task.sleep(for: .milliseconds(50))
    let woke = ContinuousClock.now
    await client.turn(first.ticket, "x", wake: true)
    let answer = try await client.next()
    #expect(answer.wake == true && answer.grid == Screen.grid(1))
    #expect(woke.duration(to: .now) < .seconds(2))
    await client.turn(answer.ticket, "y")
    #expect(try await client.next().grid == Screen.grid(2))
    #expect(client.checks.all.map(\.input) == ["", "", "x", "y"].map { Data($0.utf8) })
  }

  @Test func aWakeThatCrossesTheParkAnswerBecomesTheTurnForIt() async throws {
    var client = Client(park: .seconds(5))
    defer { client.stop() }
    let first = try await client.next()
    await client.turn(first.ticket)
    client.screen.set(5)
    let parkAnswer = try await client.next()
    #expect(parkAnswer.grid == Screen.grid(5) && parkAnswer.wake == nil)
    // The client woke before it saw that answer, so it never turns for parkAnswer.ticket.
    await client.turn(first.ticket, "z", wake: true)
    let answer = try await client.next()
    #expect(answer.wake == true && answer.grid == Screen.grid(6))
    await client.turn(parkAnswer.ticket)
    await #expect(throws: SourceError.self) { try await client.run.value }
  }

  @Test func onlyOneWakePerParkAndOnlyForTheParkedTicket() async throws {
    for second in ["old", "plain", "empty"] {
      var client = Client(Screen(echoes: false), park: .seconds(5))
      defer { client.stop() }
      let first = try await client.next()
      await client.turn(first.ticket)
      switch second {
      case "old": await client.turn(UUID(), "q", wake: true)
      case "plain": await client.turn(first.ticket, "q")
      default: await client.turn(first.ticket, "", wake: true)
      }
      await #expect(throws: SourceError.self) { try await client.run.value }
    }
  }

  @Test func aWakeForAnAnsweredInputTurnIsRefused() async throws {
    var client = Client(park: .seconds(5))
    defer { client.stop() }
    let first = try await client.next()
    await client.turn(first.ticket, "a")
    _ = try await client.next()
    await client.turn(first.ticket, "b", wake: true)
    await #expect(throws: SourceError.self) { try await client.run.value }
  }

  @Test func nonEchoingInputReturnsPreInputCheckedGridWhenScreenChangedBeforeKey() async throws {
    let screen = Screen(echoes: false)
    var client = Client(screen, park: .seconds(5))
    defer { client.stop() }
    let first = try await client.next()
    #expect(first.grid == Screen.grid(0))
    // Background output arrived and was observed by the pre-input screen check, clearing the notice.
    screen.recordCheckedGrid(4)
    await client.turn(first.ticket, "x")
    let answer = try await client.next()
    #expect(answer.grid == Screen.grid(4))
  }

  @Test func theInboxHoldsATurnAndAWakeAndRefusesMore() async throws {
    let inbox = TerminalInbox()
    let ticket = UUID()
    let waiting = Task { await inbox.arrival() }
    await inbox.deliver(TerminalTurn(ticket: ticket, input: Data()))
    await waiting.value
    await inbox.deliver(TerminalTurn(ticket: ticket, input: Data([1]), wake: true))
    await inbox.deliver(TerminalTurn(ticket: ticket, input: Data([2])))
    #expect(try await inbox.take().input.isEmpty)
    #expect(try await inbox.take().input == Data([1]))
    await #expect(throws: SourceError.self) { try await inbox.take() }
    // A cancelled wait for arrival consumes nothing.
    let other = TerminalInbox()
    let cancelled = Task { await other.arrival() }
    cancelled.cancel()
    await cancelled.value
    await other.deliver(TerminalTurn(ticket: ticket, input: Data([3])))
    #expect(try await other.take().input == Data([3]))
  }
}
