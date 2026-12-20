import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct TerminalBroadcastTests {
  static let message = "Check the package tests"

  private func review(_ source: any SessionSource, registry: SessionRegistry) async throws -> String {
    await registry.register(source)
    await registry.refreshAll()
    let id = try #require(await registry.sessions.first { $0.agentSessionID == AgentHome.sessionID }?.id)
    #expect(await registry.session(id)?.broadcastRevision == nil)
    return id
  }

  @Test(.enabled(if: FileManager.default.isExecutableFile(atPath: "/usr/bin/python3")))
  func rawTerminalsWithFreshPromptEvidenceCannotOfferOrWrite() async throws {
    let zmx = try await ZmxConformance.running(screen: "")
    defer { zmx.cleanup() }
    let (tmux, runner) = try await TmuxConformance.runningWithRunner(screen: "")
    defer { tmux.cleanup() }
    let home = try AgentHome.make()
    defer { home.cleanup() }
    let keeper = try await FakeKeyboardKeeper(home: home)
    defer { keeper.close() }
    for source: any SessionSource in [zmx.source, tmux.source, keeper.source] {
      let registry = SessionRegistry()
      let id = try await review(source, registry: registry)
      await registry.record(HookSignal(
        agentSessionID: AgentHome.sessionID,
        state: .idle,
        at: Date(),
        atInputPrompt: true
      ))
      #expect(await registry.session(id)?.broadcastRevision == nil)
      await #expect(throws: BroadcastOffer.changed) {
        try await registry.broadcast(Self.message, sessionID: id, revision: UUID())
      }
    }
    #expect(zmx.received().isEmpty && keeper.typed().isEmpty)
    #expect(!runner.requests.contains { ["if-shell", "load-buffer", "send-keys"].contains(TmuxConformance.verb($0)) })
  }

  /// This fake owns the *logical* editor and can check it synchronously with each mutation.
  private actor Editor: TerminalBroadcastSource {
    let id = "editor"
    let status = BroadcastStatus(at: Date(), app: "claude")
    let stamp = Date()
    var changeOnPaste: String?

    func discover() -> [SessionSummary] {
      var row = FixtureDemo.auth(source: id, now: stamp).session
      row.agentSessionID = AgentHome.sessionID
      row.state = .idle
      row.statusSource = .programStatus
      return [row]
    }

    func broadcastRecipient(_: String) -> TerminalBroadcastRecipient? {
      guard let process = AgentHome.broadcastProcess(AgentHome.claudePid, terminalPID: 1) else { return nil }
      return TerminalBroadcastRecipient(
        process: process,
        nativeID: AgentHome.sessionID,
        agent: .claude,
        instance: nil,
        status: status
      )
    }

    func screenAllowsBroadcast(_: String) -> Bool {
      prompt
    }

    func broadcastWriter(_: String, for _: TerminalBroadcastRecipient) -> TerminalBroadcastWriter? {
      writer
    }

    nonisolated func changes() -> AsyncStream<Void> {
      AsyncStream { $0.finish() }
    }

    func transcript(sessionID _: String, limit _: Int) -> [TranscriptEntry] {
      []
    }

    func screen(sessionID _: String) -> ScreenSnapshot? {
      nil
    }

    func send(text _: String, sessionID _: String) throws {
      throw SourceError.notSupported
    }

    func send(key _: TerminalKey, sessionID _: String) throws {
      throw SourceError.notSupported
    }

    func answer(permissionID _: String, decision _: PermissionDecision, sessionID _: String) throws {
      throw SourceError.notSupported
    }

    func changeAfterPaste(_ event: String) {
      changeOnPaste = event
    }

    var draft: String
    var prompt = true
    var pasteMode = true
    var writes: [String] = []

    init(_ draft: String) {
      self.draft = draft
    }

    func paste(_ text: String) throws {
      guard prompt, pasteMode, draft.isEmpty else { throw BroadcastOffer.changed }
      draft = text
      writes.append("paste")
      if let changeOnPaste {
        change(changeOnPaste)
      }
    }

    func submit(_ text: String) throws {
      guard prompt, draft.utf8.elementsEqual(text.utf8) else { throw BroadcastOffer.changed }
      writes.append("enter")
    }

    func change(_ event: String) {
      switch event {
      case "permission": prompt = false
      case "edit": draft += " local edit"
      case "paste disabled": pasteMode = false
      default: break
      }
    }

    nonisolated var writer: TerminalBroadcastWriter {
      TerminalBroadcastWriter(
        pasteIfEmpty: { try await self.paste($0) },
        submitIfExact: { try await self.submit($0) },
        delay: .zero
      )
    }
  }

  @Test func onlyAnEmptyComposerAcceptsTheReviewedPaste() async throws {
    let edited = Editor("local draft")
    let refusal = await #expect(throws: WireError.self) { try await edited.writer.send(Self.message) { true } }
    #expect(refusal?.noSessionInput == true)
    #expect(await edited.writes.isEmpty)
    #expect(await edited.draft == "local draft")
    let disabled = Editor("")
    await disabled.change("paste disabled")
    await #expect(throws: BroadcastOffer.changed) { try await disabled.writer.send("two\nlines") { true } }
    #expect(await disabled.writes.isEmpty)
    let empty = Editor("")
    try await empty.writer.send(Self.message) { true }
    #expect(await empty.writes == ["paste", "enter"])
  }

  @Test(arguments: ["permission", "edit", "changed revision"])
  func aChangeAfterPasteLeavesTheEditorAlone(_ event: String) async throws {
    let editor = Editor("")
    let error = await #expect(throws: WireError.self) {
      try await editor.writer.send(Self.message) {
        if await !editor.writes.isEmpty {
          await editor.change(event)
          return event != "changed revision"
        }
        return true
      }
    }
    #expect(error?.noSessionInput != true && error?.message.contains("Needs attention") == true)
    #expect(await editor.writes == ["paste"])
    #expect(await editor.draft == Self.message + (event == "edit" ? " local edit" : ""))
  }

  @Test func hostConsumesOfferAfterPasteWhenPermissionPromptTakesOver() async throws {
    let editor = Editor("")
    let registry = SessionRegistry()
    await registry.register(editor)
    await registry.refreshAll()
    let id = "editor:auth"
    let revision = try #require(await registry.session(id)?.broadcastRevision)
    await editor.changeAfterPaste("permission")
    let error = await #expect(throws: WireError.self) {
      try await registry.broadcast(Self.message, sessionID: id, revision: revision)
    }
    #expect(error?.message.contains("Needs attention") == true)
    await #expect(throws: BroadcastOffer.changed) {
      try await registry.broadcast(Self.message, sessionID: id, revision: revision)
    }
    #expect(await editor.writes == ["paste"])
  }

  @Test func nestedHookDoesNotOfferTheParentPrompt() throws {
    let child = Data(#"{"session_id":"parent","agent_id":"child","hook_event_name":"Stop"}"#.utf8)
    #expect(try !ClaudeHookEvent.parse(child).atInputPrompt)
  }

  @Test func screenVetoAndPromptBoundaries() throws {
    #expect(try !TerminalBroadcastWriter.permitsInput(Fixture.text("synthetic/screens/codex-approval.txt")))
    var records = ProgramStatusRecords()
    var idle = ProgramStatusReport(state: .idle, id: "")
    idle.app = "codex"
    records.apply(.report(idle), at: Date())
    let first = try #require(records.summary?.broadcastStatus)
    records.apply(.report(.init(state: .working, id: "child")), at: Date())
    records.apply(.report(.init(state: .clear, id: "child")), at: Date())
    #expect(records.summary?.broadcastStatus == nil)
    records.apply(.report(idle), at: Date())
    #expect(records.summary?.broadcastStatus?.revision != first.revision)
    records.processExited(at: Date())
    #expect(records.summary?.broadcastStatus == nil)
  }
}
