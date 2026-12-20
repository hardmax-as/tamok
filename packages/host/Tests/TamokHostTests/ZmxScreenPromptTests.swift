import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

/// The agent screen an inert zmx serves. Tests change it between steps.
private final class FakeScreen: Sendable {
  private let text: Mutex<String>

  init(_ text: String) {
    self.text = Mutex(text)
  }

  func show(_ next: String) {
    text.withLock { $0 = next }
  }

  var current: String {
    text.withLock { $0 }
  }
}

// MARK: - One answer per screen-read appearance

extension ZmxSourceTests {
  private static func promptWorld() throws -> (World, FakeScreen) {
    let approval = try Fixture.text("synthetic/screens/codex-approval.txt")
    let screen = FakeScreen(approval)
    let world = try makeWorld { request in
      request.arguments == ["history", "supa-codex", "--screen"] ? .ok(screen.current) : nil
    }
    return (world, screen)
  }

  private static func codexRow(_ world: World) async throws -> SessionSummary {
    try #require(try await world.source.discover().first { $0.id.hasPrefix("zmx:supa-codex~") })
  }

  @Test func anIdenticalDialogAfterItClosedGetsANewIdentity() async throws {
    let (world, screen) = try Self.promptWorld()
    defer { world.temp.cleanup() }
    let approval = screen.current
    let row = try await Self.codexRow(world)
    let first = try #require(row.pendingPermission)
    screen.show("")
    #expect(try await Self.codexRow(world).pendingPermission == nil)
    // The next operation asks the same question with the same choices.
    screen.show(approval)
    let second = try #require(try await Self.codexRow(world).pendingPermission)
    #expect(second.id != first.id)
    #expect(second.summary == first.summary && second.choices == first.choices)
    await #expect(throws: SourceError.stalePrompt) {
      try await world.source.answer(permissionID: first.id, decision: .answer(first.choices[2]), sessionID: row.id)
    }
    #expect(world.transport.writes.isEmpty)
    try await world.source.answer(permissionID: second.id, decision: .answer(second.choices[2]), sessionID: row.id)
    #expect(world.transport.writes == [PtyWrite(target: "supa-codex", bytes: "3")])
  }

  @Test func aSameLabelDialogBehindNewOutputIsRefusedBeforeTheNextPass() async throws {
    let (world, screen) = try Self.promptWorld()
    defer { world.temp.cleanup() }
    let approval = screen.current
    let row = try await Self.codexRow(world)
    let first = try #require(row.pendingPermission)
    let next = approval.replacingOccurrences(of: "• Ran cargo build -p core", with: "• Ran cargo test -p core")
    try #require(next != approval)
    // No discovery pass runs between the swap and the tap. The answer itself must notice.
    screen.show(next)
    await #expect(throws: WireError.self) {
      try await world.source.answer(permissionID: first.id, decision: .answer(first.choices[2]), sessionID: row.id)
    }
    #expect(world.transport.writes.isEmpty)
    let fresh = try #require(try await Self.codexRow(world).pendingPermission)
    #expect(fresh.id != first.id)
  }

  @Test func incompleteReplacementBetweenPollsCannotReceiveAnEarlierPositiveAnswer() async throws {
    let (world, screen) = try Self.promptWorld()
    defer { world.temp.cleanup() }
    let row = try await Self.codexRow(world)
    let card = try #require(row.pendingPermission)
    let truncated = screen.current.replacingOccurrences(of: "$ cargo test -p core", with: "$ cargo test …")
    screen.show(truncated)
    await #expect(throws: WireError.self) {
      try await world.source.answer(permissionID: card.id, decision: .answer(card.choices[0]), sessionID: row.id)
    }
    #expect(world.transport.writes.isEmpty)
  }

  @Test func concurrentScreenAnswersSendAtMostOneDigit() async throws {
    let (world, _) = try Self.promptWorld()
    defer { world.temp.cleanup() }
    let row = try await Self.codexRow(world)
    let card = try #require(row.pendingPermission)
    let source = world.source
    async let first: Bool = await (try? source.answer(
      permissionID: card.id, decision: .answer(card.choices[2]), sessionID: row.id
    )) != nil
    async let second: Bool = await (try? source.answer(
      permissionID: card.id, decision: .answer(card.choices[2]), sessionID: row.id
    )) != nil
    let accepted = await [first, second].count(where: \.self)
    #expect(accepted == 1)
    #expect(world.transport.writes == [PtyWrite(target: "supa-codex", bytes: "3")])
  }

  @Test func failedScreenReadCannotClearAKnownPermissionWait() async throws {
    let dialog = try Fixture.text("synthetic/screens/codex-approval.txt")
    let readable = Mutex(true)
    let world = try Self.makeWorld { request in
      guard request.arguments == ["history", "supa-codex", "--screen"] else { return nil }
      return readable.withLock { $0 } ? .ok(dialog) : CommandResult(status: 1, stdout: Data())
    }
    defer { world.temp.cleanup() }
    let row = try await Self.codexRow(world)
    let original = try #require(row.pendingPermission)
    readable.withLock { $0 = false }
    let refreshed = try await Self.codexRow(world)
    #expect(refreshed.pendingPermission?.id == original.id)
    await #expect(throws: WireError.self) { try await world.source.send(key: .one, sessionID: row.id) }
    #expect(world.transport.writes.isEmpty)
  }

  @Test(arguments: [true, false]) func aProcessScanMissKeepsTheCardUntilFreshScreenEvidenceClearsIt(
    includeShellSessions: Bool
  ) async throws {
    let dialog = try Fixture.text("synthetic/screens/codex-approval.txt")
    let processes = Mutex(true)
    let screen = Mutex<String?>(dialog)
    let world = try Self.makeWorld(includeShellSessions: includeShellSessions) { request in
      if request.executable == "/bin/ps", request.arguments.first == "-axo", !processes.withLock({ $0 }) {
        return CommandResult(status: 1, stdout: Data())
      }
      guard request.arguments == ["history", "supa-codex", "--screen"] else { return nil }
      return screen.withLock { $0 }.map(CommandResult.ok) ?? CommandResult(status: 1, stdout: Data())
    }
    defer { world.temp.cleanup() }
    let row = try await Self.codexRow(world)
    let card = try #require(row.pendingPermission)
    processes.withLock { $0 = false }
    screen.withLock { $0 = nil }
    let missed = try await Self.codexRow(world)
    #expect(missed.id == row.id && missed.terminalInstance == row.terminalInstance)
    #expect(missed.pendingPermission == card && missed.state == .needsYou(reason: .question))
    #expect(missed.codexConversationScope == nil && missed.capabilities.contains(.readScreen))
    #expect(missed.capabilities.isDisjoint(with: [.sendText, .sendKeys, .answerPermission, .liveDraft]))
    await #expect(throws: SourceError.self) {
      try await world.source.send(key: .one, sessionID: row.id)
    }

    processes.withLock { $0 = true }
    let recovered = try await Self.codexRow(world)
    #expect(recovered.pendingPermission == card && recovered.agent == "codex")
    await #expect(throws: WireError.self) {
      try await world.source.send(key: .one, sessionID: row.id)
    }
    #expect(world.transport.writes.isEmpty)

    // Even if the agent scan is still inconclusive, a complete new capture clears the cached card while
    // transient-scan continuity keeps the live agent row read-only until ps recovers or expires.
    processes.withLock { $0 = false }
    screen.withLock { $0 = "" }
    let cleared = try #require(try await world.source.discover().first { $0.id == row.id })
    #expect(cleared.pendingPermission == nil)
    #expect(cleared.agent == "codex")
    #expect(cleared.capabilities.isDisjoint(with: [.sendText, .sendKeys, .answerPermission, .liveDraft]))
    processes.withLock { $0 = true }
    #expect(try await Self.codexRow(world).pendingPermission == nil)
  }

  @Test func aNewVerifiedTerminalInstanceCannotInheritAnOldCard() async throws {
    let dialog = try Fixture.text("synthetic/screens/codex-approval.txt")
    let instance = Mutex(UUID())
    let readable = Mutex(true)
    let identity: @Sendable (ZmxSessionEntry) -> UUID? = { entry in
      entry.name == "supa-codex" ? instance.withLock { $0 } : ZmxFixtureTransport.instance(entry)
    }
    let world = try Self.makeWorld(instance: .init(resolve: identity)) { request in
      guard request.arguments == ["history", "supa-codex", "--screen"] else { return nil }
      return readable.withLock { $0 } ? .ok(dialog) : CommandResult(status: 1, stdout: Data())
    }
    defer { world.temp.cleanup() }
    let original = try await Self.codexRow(world)
    let card = try #require(original.pendingPermission)
    instance.withLock { $0 = UUID() }
    readable.withLock { $0 = false }
    let replacement = try await Self.codexRow(world)
    #expect(replacement.id != original.id && replacement.pendingPermission == nil)
    readable.withLock { $0 = true }
    let fresh = try #require(try await Self.codexRow(world).pendingPermission)
    #expect(fresh.id != card.id)
  }

  @Test(arguments: [false, true]) func dialogAfterTextWithholdsEnter(live: Bool) async throws {
    let screen = FakeScreen("Ordinary composer")
    let dialog = try Fixture.text("synthetic/screens/claude-permission-boxed.txt")
    let world = try Self.makeWorld { request in
      request.arguments == ["history", "supa-claude", "--screen"] ? .ok(screen.current) : nil
    }
    defer { world.temp.cleanup() }
    let row = try #require(try await world.source.discover().first { $0.id.hasPrefix("zmx:supa-claude~") })
    let instance = try #require(row.terminalInstance)
    world.transport.state.withLock { $0.onInput = { screen.show(dialog) } }
    let partial = TerminalInputCheck.partial
    await #expect(throws: live ? DeliveredInput.edit.followedByFailure(partial) : partial) {
      if live {
        try await world.source.typeLiveDraft(
          .init(deleteCount: 0, insert: "hello"),
          enter: true,
          sessionID: row.id,
          instance: instance
        )
      } else {
        try await world.source.send(text: "hello", sessionID: row.id)
      }
    }
    let expected = live ? "hello" : ZmxParsers.textChunks("hello")[0]
    #expect(world.transport.writes == [PtyWrite(target: "supa-claude", bytes: expected)])
    await #expect(throws: WireError.self) { try await world.source.send(key: .enter, sessionID: row.id) }
    await #expect(throws: WireError.self) { try await world.source.paste(text: "1", sessionID: row.id) }
    #expect(world.transport.writes.count == 1)
  }

  @Test func changedRenderedEvidenceRequiresAnotherReview() async throws {
    let (world, screen) = try Self.promptWorld()
    defer { world.temp.cleanup() }
    let approval = screen.current
    let card = try #require(try await Self.codexRow(world).pendingPermission)
    let moved = approval
      .replacingOccurrences(of: "Press enter to confirm or esc to cancel", with: "Press enter to confirm")
      .replacingOccurrences(of: "› 1. Yes", with: "  1. Yes")
      .replacingOccurrences(of: "  2. Yes", with: "› 2. Yes")
    try #require(moved != approval)
    screen.show(moved)
    let same = try #require(try await Self.codexRow(world).pendingPermission)
    #expect(same.id != card.id)
  }
}
