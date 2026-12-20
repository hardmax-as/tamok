import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct TerminalSheetTests {
  private let id = "tmux:default:%0"

  @Test func theSameRecipientAcceptsOnePasteWithoutEnter() async throws {
    let (world, runner) = try await TmuxConformance.runningWithRunner(screen: "ready")
    defer { world.cleanup() }
    let registry = SessionRegistry()
    await registry.register(world.source)
    await registry.refreshAll()
    let revision = try #require(await registry.session(id)?.keyboardRevision)
    try await registry.sheetInput(.paste("fixture"), sessionID: id, revision: revision)
    let commands = runner.requests.map(TmuxConformance.verb)
    #expect(commands.count(where: { $0 == "paste-buffer" }) == 1)
    #expect(!commands.contains("send-keys"))
  }

  @Test(arguments: [TerminalSheetInput.key(.enter), .paste("fixture")])
  func replacementInSamePaneRefusesCapturedInput(_ input: TerminalSheetInput) async throws {
    let home = try AgentHome.make()
    defer { home.cleanup() }
    let list = try Fixture.text("real/tmux/list-panes.txt")
    let replaced = Mutex(false)
    let runner = FakeCommandRunner { request in
      if request.executable == TmuxConformance.tmux {
        switch TmuxConformance.verb(request) {
        case "list-panes": return .ok(list)
        case "capture-pane": return .ok("ready")
        default: return .ok("")
        }
      }
      if request.executable == "/bin/ps", request.arguments.first == "-axo" {
        let original = TmuxConformance.processes
        return .ok(replaced.withLock { $0 } ? original.replacingOccurrences(
          of: "30001 20001 claude",
          with: "40001 20001 codex"
        ) : original)
      }
      return home.respondCommon(request)
    }
    let source = TmuxConformance.makeSource(home: home, runner: runner, sockets: [TmuxConformance.socket])
    let registry = SessionRegistry()
    await registry.register(source)
    await registry.refreshAll()
    let revision = try #require(await registry.session(id)?.keyboardRevision)
    replaced.withLock { $0 = true }
    await #expect(throws: SessionRegistry.sheetChanged) {
      try await registry.sheetInput(input, sessionID: id, revision: revision)
    }
    #expect(!runner.requests.contains { ["send-keys", "paste-buffer"].contains(TmuxConformance.verb($0)) })
  }

  @Test(arguments: [TerminalSheetInput.key(.enter), .paste("fixture")])
  func replacementDuringTheScreenReadRefusesCapturedInput(_ input: TerminalSheetInput) async throws {
    let home = try AgentHome.make()
    defer { home.cleanup() }
    let list = try Fixture.text("real/tmux/list-panes.txt")
    let captures = Mutex<Int?>(nil)
    let runner = FakeCommandRunner { request in
      if request.executable == TmuxConformance.tmux {
        switch TmuxConformance.verb(request) {
        case "list-panes": return .ok(list)
        case "capture-pane":
          if request.arguments.last == "%0" {
            captures.withLock {
              if let count = $0 {
                $0 = count + 1
              }
            }
          }
          return .ok("ready")
        default: return .ok("")
        }
      }
      if request.executable == "/bin/ps", request.arguments.first == "-axo" {
        let original = TmuxConformance.processes
        return .ok(captures.withLock { ($0 ?? 0) >= 2 } ? original.replacingOccurrences(
          of: "30001 20001 claude",
          with: "40001 20001 codex"
        ) : original)
      }
      return home.respondCommon(request)
    }
    let source = TmuxConformance.makeSource(home: home, runner: runner, sockets: [TmuxConformance.socket])
    let registry = SessionRegistry()
    await registry.register(source)
    await registry.refreshAll()
    let revision = try #require(await registry.session(id)?.keyboardRevision)
    captures.withLock { $0 = 0 }

    await #expect(throws: SessionRegistry.sheetChanged) {
      try await registry.sheetInput(input, sessionID: id, revision: revision)
    }
    #expect(captures.withLock { ($0 ?? 0) >= 2 })
    #expect(await registry.session(id)?.keyboardRevision != revision)
    #expect(!runner.requests.contains { ["send-keys", "paste-buffer"].contains(TmuxConformance.verb($0)) })
  }

  @Test func aPromptDuringBufferLoadingStopsPasteBeforeItReachesTmux() async throws {
    let home = try AgentHome.make()
    defer { home.cleanup() }
    let list = try Fixture.text("real/tmux/list-panes.txt")
    let pending = Mutex(false)
    let runner = FakeCommandRunner { request in
      if request.executable == TmuxConformance.tmux {
        switch TmuxConformance.verb(request) {
        case "list-panes": return .ok(list)
        case "load-buffer": pending.withLock { $0 = true }; return .ok("")
        case "capture-pane": return .ok(pending.withLock { $0 } ? "Do you want to proceed?" : "ready")
        default: return .ok("")
        }
      }
      if request.executable == "/bin/ps", request.arguments.first == "-axo" {
        return .ok(TmuxConformance.processes)
      }
      return home.respondCommon(request)
    }
    let source = TmuxConformance.makeSource(home: home, runner: runner, sockets: [TmuxConformance.socket])
    let registry = SessionRegistry()
    await registry.register(source)
    await registry.refreshAll()
    let revision = try #require(await registry.session(id)?.keyboardRevision)
    try await registry.sheetInput(.key(.tab), sessionID: id, revision: revision)
    await #expect(throws: SessionRegistry.sheetChanged) {
      try await registry.sheetInput(.paste("fixture"), sessionID: id, revision: revision)
    }
    let commands = runner.requests.map(TmuxConformance.verb)
    #expect(commands.contains("send-keys") && commands.contains("delete-buffer") && !commands.contains("paste-buffer"))
  }

  @Test func stateOnlyAndStructuredPermissionWithdrawTheSheetAcrossDevices() async throws {
    var row = FixtureDemo.auth(source: "fixture", now: .now).session
    row.state = .idle
    row.pendingPermission = nil
    let source = FixtureSource(id: "fixture", sessions: [row])
    let registry = SessionRegistry()
    await registry.register(source)
    let id = row.id.hasPrefix("fixture:") ? row.id : "fixture:" + row.id
    for structured in [false, true] {
      await registry.refreshAll()
      let revision = try #require(await registry.session(id)?.keyboardRevision)
      row.state = .needsYou(reason: .permission)
      if structured {
        row.pendingPermission = PermissionRequest(
          id: "p",
          kind: .toolUse,
          tool: "Edit",
          summary: "Edit",
          detail: "Review",
          askedAt: .now
        )
      }
      await source.add(row)
      for input in [TerminalSheetInput.key(.enter), .paste("1")] {
        await #expect(throws: SessionRegistry.sheetChanged) {
          try await registry.sheetInput(input, sessionID: id, revision: revision)
        }
      }
      #expect(await registry.session(id)?.keyboardRevision == nil)
      row.state = .idle
      row.pendingPermission = nil
      await source.add(row)
      await registry.refreshAll()
      #expect(await registry.session(id)?.keyboardRevision != revision)
    }
    #expect(await source.recordedWrites.isEmpty)
  }
}
