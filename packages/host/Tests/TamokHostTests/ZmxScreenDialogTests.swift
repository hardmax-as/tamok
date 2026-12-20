import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

// MARK: - Screen-parsed choice dialogs (TAM-19)

extension ZmxSourceTests {
  @Test func aChoiceDialogOnAnAgentScreenNeedsYouAsAnUncertainQuestion() async throws {
    let world = try Self.makeWorld(screens: ["supa-codex": Fixture.text("synthetic/screens/codex-approval.txt")])
    defer { world.temp.cleanup() }
    let sessions = try await world.source.discover()
    let codex = try #require(sessions.first { $0.id.hasPrefix("zmx:supa-codex~") })
    #expect(codex.state == .needsYou(reason: .question))
    #expect(codex.statusSource == .heuristic)
    #expect(codex.capabilities.contains(.answerPermission))
    let request = try #require(codex.pendingPermission)
    #expect(request.kind == .question)
    #expect(request.tool == ScreenDialog.toolName)
    #expect(request.choices.count == 3)
    // The dialog is newer than anything the adapter knew, so an older hook signal cannot hide it.
    #expect(codex.updatedAt == request.askedAt)
    // Sessions without a dialog are unchanged; shells are never screen-read during discovery.
    let claude = try #require(sessions.first { $0.id.hasPrefix("zmx:supa-claude~") })
    #expect(claude.pendingPermission == nil)
    #expect(claude.state == .working)
    #expect(world.runner.requests(Self.zmx, ["history", "plain"]).isEmpty)
    #expect(world.runner.requests(Self.zmx, ["history", "supa-codex", "--screen"]).count == 1)
    #expect(world.runner.requests(Self.zmx, ["send"]).isEmpty, "discovery never types")
  }

  @Test func aNumberedListOnScreenIsNotADialog() async throws {
    let world = try Self.makeWorld(screens: ["supa-codex": Fixture.text("real/zmx/screens/shell-numbered-list.txt")])
    defer { world.temp.cleanup() }
    let codex = try #require(try await world.source.discover().first { $0.id.hasPrefix("zmx:supa-codex~") })
    #expect(codex.pendingPermission == nil)
    #expect(codex.state == .idle)
  }

  @Test func aCommandOutputPrefixCannotIdentifyTheCurrentTerminalDialog() async throws {
    let screen = try Fixture.text("synthetic/screens/codex-approval.txt")
    let world = try Self.makeWorld { request in
      guard request.arguments == ["history", "supa-codex", "--screen"] else { return nil }
      return CommandResult(status: 0, stdout: Data(screen.utf8), truncated: true)
    }
    defer { world.temp.cleanup() }
    let row = try #require(try await world.source.discover().first { $0.id.hasPrefix("zmx:supa-codex~") })
    #expect(row.pendingPermission == nil)
    #expect(world.transport.writes.isEmpty)
  }

  @Test func theSameDialogKeepsItsIdAndTime() async throws {
    let world = try Self.makeWorld(screens: ["supa-codex": Fixture.text("synthetic/screens/codex-approval.txt")])
    defer { world.temp.cleanup() }
    let first = try await world.source.discover().first { $0.id.hasPrefix("zmx:supa-codex~") }?.pendingPermission
    try await Task.sleep(for: .milliseconds(20))
    let second = try await world.source.discover().first { $0.id.hasPrefix("zmx:supa-codex~") }?.pendingPermission
    #expect(first != nil)
    #expect(first == second)
  }

  @Test func completeScreenEvidenceAnswersExplicitChoiceOnce() async throws {
    let world = try Self.makeWorld(screens: ["supa-codex": Fixture.text("synthetic/screens/codex-approval.txt")])
    defer { world.temp.cleanup() }
    let codex = try #require(try await world.source.discover().first { $0.id.hasPrefix("zmx:supa-codex~") })
    let request = try #require(codex.pendingPermission)
    #expect(request.evidenceComplete == true && request.detail.contains("$ cargo test -p core"))
    #expect(request.refusalChoice == request.choices[2])
    try await world.source.answer(
      permissionID: request.id,
      decision: .answer(request.choices[2]),
      sessionID: codex.id
    )
    #expect(world.transport.writes == [PtyWrite(target: "supa-codex", bytes: "3")])
    await #expect(throws: SourceError.stalePrompt) {
      try await world.source.answer(
        permissionID: request.id,
        decision: .answer(request.choices[2]),
        sessionID: codex.id
      )
    }
    #expect(world.transport.writes.count == 1)
  }

  @Test func answeringAGoneOrChangedDialogTypesNothing() async throws {
    let world = try Self.makeWorld(screens: ["supa-codex": Fixture.text("synthetic/screens/codex-approval.txt")])
    defer { world.temp.cleanup() }
    let codex = try #require(try await world.source.discover().first { $0.id.hasPrefix("zmx:supa-codex~") })
    let request = try #require(codex.pendingPermission)
    await #expect(throws: SourceError.stalePrompt) {
      try await world.source.answer(
        permissionID: "screen-0000",
        decision: .answer("Yes, proceed (y)"),
        sessionID: codex.id
      )
    }
    await #expect(throws: SourceError.stalePrompt) {
      try await world.source.answer(
        permissionID: request.id,
        decision: .answer("Not a choice"),
        sessionID: codex.id
      )
    }
    await #expect(throws: SourceError.notSupported) {
      try await world.source.answer(permissionID: request.id, decision: .allow, sessionID: codex.id)
    }
    // The dialog closed at the Mac before the tap arrived.
    let closed = try Self.makeWorld()
    defer { closed.temp.cleanup() }
    _ = try await closed.source.discover()
    await #expect(throws: SourceError.stalePrompt) {
      try await closed.source.answer(
        permissionID: request.id,
        decision: .answer("Yes, proceed (y)"),
        sessionID: closed.selection("supa-codex")
      )
    }
    #expect(world.runner.requests(Self.zmx, ["send"]).isEmpty)
    #expect(closed.transport.writes.isEmpty && world.transport.writes.isEmpty)
  }
}
