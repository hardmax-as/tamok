import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct CodexResumeTests {
  private let threadA = "019d0000-0000-7000-8000-00000000000a"
  private let threadB = "019d0000-0000-7000-8000-00000000000b"

  func rollout(_ home: AgentHome, id: String, initial: Bool) throws -> URL {
    let started = try #require(ProcessInspector.parseStartTimes("30002 " + home.lstart)[30002])
    let stamp = started.addingTimeInterval(initial ? 1 : -86400).formatted(.iso8601)
    let meta = JSONTest.line(["type": "session_meta", "payload": [
      "id": id, "cwd": AgentHome.codexCwd, "timestamp": stamp, "git": ["branch": "feature/at-launch"],
    ]])
    func message(_ role: String, _ text: String) -> String {
      JSONTest.line(["type": "response_item", "payload": ["type": "message", "role": role, "content": text]])
    }
    func tool(_ call: String) -> String {
      JSONTest.line(["type": "response_item", "payload": ["type": "function_call", "name": "read", "call_id": call]])
    }
    let rows = initial ? [message("user", "/resume"), message("assistant", "Initial reply")] :
      [
        message("user", "Continue"),
        tool("call-one"),
        tool("call-two"),
        message("assistant", "Resumed reply"),
        JSONTest.line(["type": "compacted", "payload": ["summary": String(repeating: "x", count: 6000)]]),
      ]
    return try home.temp.write(
      "codex/sessions/2026/11/27/rollout-2026-11-27T10-00-00-\(id).jsonl",
      ([meta] + rows).joined(separator: "\n") + "\n"
    )
  }

  private func twoTerminals(
    home: AgentHome, other: URL, otherID: String, currentPath: @escaping @Sendable () -> String
  ) -> FakeCommandRunner {
    FakeCommandRunner { request in
      if request.executable == "/usr/sbin/lsof", request.arguments.contains("-F0pftan") {
        let path = currentPath()
        return .ok("p30002\0\nf12\0aw\0tREG\0n" + path + "\0\np30004\0\nf17\0au\0tREG\0n" + other.path + "\0\n")
      }
      if request.executable == ZmxConformance.zmx {
        let extra = "\nname=other\tpid=10004\tcreated=1795800000\tcwd=" + AgentHome.codexCwd
        return .ok(request.arguments.first == "ls" ? ZmxConformance.list + extra : "")
      }
      if request.executable == "/bin/ps", request.arguments.first == "-axo" {
        return .ok(ZmxConformance.processes + "\n10004 1 zsh\n30004 10004 codex resume " + otherID)
      }
      if request.executable == "/usr/sbin/lsof" {
        return .ok(home.lsofOutput + "\np30004\nn" + AgentHome.codexCwd + "\n")
      }
      if request.executable == "/bin/ps" {
        return .ok("30002 " + home.lstart + "\n30004 " + home.lstart)
      }
      if request.executable == "/usr/bin/git", request.arguments.contains(AgentHome.codexCwd) {
        return .ok(request.arguments.contains("--show-toplevel") ? AgentHome.codexCwd : "feature/after-launch")
      }
      return home.respondCommon(request)
    }
  }

  @Test func oneTerminalFollowsItsWriterAcrossResumeAndReconnect() async throws {
    let home = try AgentHome.make()
    defer { home.cleanup() }
    let a = try rollout(home, id: threadA, initial: true)
    let b = try rollout(home, id: threadB, initial: false)
    let otherID = "019d0000-0000-7000-8000-00000000000c"
    let other = try rollout(home, id: otherID, initial: true)
    let index = [threadA, threadB, otherID].map { JSONTest.line(["id": $0, "thread_name": "Shared title"]) }
    _ = try home.temp.write("codex/session_index.jsonl", index.joined(separator: "\n"))
    let writer = Mutex(a.path)
    let runner = twoTerminals(home: home, other: other, otherID: otherID) { writer.withLock { $0 } }
    let config = CodexEnricher.Configuration(baseDirectory: home.codexDirectory, transcriptTailBytes: 4096)
    func source() -> ZmxSource {
      var sourceConfig = ZmxSource.Configuration(zmxPath: ZmxConformance.zmx)
      sourceConfig.instanceID = ZmxFixtureTransport.instance
      return ZmxSource(
        configuration: sourceConfig, runner: runner,
        claude: home.claude(runner: runner), codex: CodexEnricher(configuration: config),
        worktrees: WorktreeResolver(runner: runner)
      )
    }
    let first = source()
    let initial = try #require(try await first.discover().first { $0.id.hasPrefix("zmx:supa-codex~") })
    #expect(try await first.transcript(sessionID: initial.id, limit: 8).map(\.text) == ["/resume", "Initial reply"])
    writer.withLock { $0 = b.path }
    for connection in [first, source()] {
      let sessions = try await connection.discover()
      let row = try #require(sessions.first { $0.id.hasPrefix("zmx:supa-codex~") })
      let sibling = try #require(sessions.first { $0.id.hasPrefix("zmx:other~") })
      #expect(row.id == initial.id)
      #expect(sibling.agentSessionID == otherID)
      #expect(sibling.title == row.title && row.title == "Shared title")
      #expect(row.agentSessionID == threadB)
      #expect(row.codexConversationScope == nil && row.capabilities.contains(.sendText))
      let entries = try await connection.transcript(sessionID: row.id, limit: 8)
      #expect(entries.map(\.role) == [.user, .tool, .tool, .assistant])
      #expect(entries.last?.text == "Resumed reply")
    }
  }

  @Test func sharedDaemonHookJoinsItsScannedTerminalAcrossBranchChanges() async throws {
    let home = try AgentHome.make()
    defer { home.cleanup() }
    _ = try rollout(home, id: threadA, initial: true)
    _ = try home.temp.write("codex/thread-writer-locks/\(threadA).lock", "")
    let sibling = try rollout(home, id: threadB, initial: false)
    let runner = twoTerminals(home: home, other: sibling, otherID: threadB) { "" }
    let source = ZmxConformance.makeSource(home: home, runner: runner)
    let registry = SessionRegistry()
    let line = try #require(Fixture.text("real/codex/hooks.jsonl").split(separator: "\n").first {
      $0.contains("PreToolUse")
    })
    let payload = line.replacingOccurrences(of: "/work/example", with: AgentHome.codexCwd)
    let event = try ClaudeHookEvent.parse(Data(payload.utf8))
    let signal = HookSignal(
      agentSessionID: event.sessionID, agent: .codex, zmxSession: "other", cwd: event.cwd,
      state: .working, at: Date(), activity: event.activity
    )
    await registry.record(signal)
    #expect(await registry.session("hook:" + threadA) != nil)
    await registry.register(source)
    await registry.refreshAll()
    let row = try #require(await registry.sessions.first { $0.id.hasPrefix("zmx:supa-codex~") })
    let other = try #require(await registry.sessions.first { $0.id.hasPrefix("zmx:other~") })
    #expect(await registry.session("hook:" + threadA) == nil)
    #expect(row.state == .working && row.statusSource == .hook)
    #expect(row.branch == "feature/after-launch")
    #expect(row.inboxRow?.activityLine == "$ pwd")
    #expect(row.codexConversationScope != nil && row.agentSessionID == nil)
    #expect(row.capabilities.isDisjoint(with: [.sendText, .sendKeys, .answerPermission, .readTranscript]))
    #expect(other.agentSessionID == threadB && other.statusSource != .hook)

    // A second loaded root without a terminal owner makes the launch match ambiguous after /resume.
    let unassigned = "019d0000-0000-7000-8000-00000000000c"
    _ = try rollout(home, id: unassigned, initial: false)
    _ = try home.temp.write("codex/thread-writer-locks/\(unassigned).lock", "")
    await registry.refreshAll()
    #expect(await registry.session("hook:" + threadA) != nil)
    #expect(await registry.session(row.id)?.statusSource != .hook)
  }

  @Test func aDiscoveredClientCannotWriteAfterLosingItsRollout() async throws {
    let home = try AgentHome.make()
    defer { home.cleanup() }
    let direct = try rollout(home, id: threadA, initial: true)
    let otherID = "019d0000-0000-7000-8000-00000000000c"
    let other = try rollout(home, id: otherID, initial: true)
    _ = try home.temp.write("codex/thread-writer-locks/\(threadA).lock", "")
    let writer = Mutex(direct.path)
    let runner = twoTerminals(home: home, other: other, otherID: otherID) { writer.withLock { $0 } }
    let source = ZmxConformance.makeSource(home: home, runner: runner)
    let row = try #require(try await source.discover().first { $0.id.hasPrefix("zmx:supa-codex~") })
    #expect(row.agentSessionID == threadA && row.capabilities.contains(.sendText))
    writer.withLock { $0 = "" }
    await #expect(throws: SourceError.stalePrompt) { try await source.send(text: "fixture", sessionID: row.id) }
    #expect(runner.requests(ZmxConformance.zmx, ["send"]).isEmpty)
  }

  @Test func unresolvedTerminalRefusesInput() async throws {
    let home = try AgentHome.make()
    defer { home.cleanup() }
    _ = try rollout(home, id: threadA, initial: true)
    _ = try rollout(home, id: threadB, initial: false)
    _ = try home.temp.write("codex/thread-writer-locks/\(threadB).lock", "")
    let runner = FakeCommandRunner { request in
      if request.executable == ZmxConformance.zmx {
        return .ok(request.arguments.first == "ls" ? ZmxConformance.list : "")
      }
      if request.arguments.first == "-axo" {
        return .ok(ZmxConformance.processes)
      }
      return home.respondCommon(request)
    }
    let source = ZmxConformance.makeSource(home: home, runner: runner)
    let row = try #require(try await source.discover().first { $0.id.hasPrefix("zmx:supa-codex~") })
    #expect(row.capabilities.isDisjoint(with: [.sendText, .sendKeys, .answerPermission]))
    await #expect(throws: SourceError.self) { try await source.send(key: .enter, sessionID: row.id) }
    #expect(runner.requests(ZmxConformance.zmx, ["send"]).isEmpty)
  }

  @Test func anInactiveLaunchCannotIdentifyASharedDaemonClient() async throws {
    let home = try AgentHome.make()
    defer { home.cleanup() }
    _ = try rollout(home, id: threadA, initial: true)
    _ = try rollout(home, id: threadB, initial: false)
    _ = try home.temp.write("codex/thread-writer-locks/\(threadB).lock", "")
    let started = try #require(ProcessInspector.parseStartTimes("30002 " + home.lstart)[30002])
    let process = CodexProcess(pid: 30002, cwd: AgentHome.codexCwd, startedAt: started)
    let result = await home.codex().enrich(processes: [process])
    #expect(result[30002]?.agentSessionID == nil)
    #expect(result[30002]?.transcriptPath == nil)
    var chosen = process
    chosen.resumedThreadID = threadB
    #expect(await home.codex().enrich(processes: [chosen])[30002]?.agentSessionID == threadB)
  }
}

extension CodexResumeTests {
  @Test func anOpenSubscriptionClearsAAndWaitsForB() async {
    let registry = SessionRegistry()
    let source = FixtureSource(id: "zmx")
    var row = SessionSummary(
      id: "terminal", title: "Session", agent: "codex", source: "zmx", cwd: "/example",
      state: .idle, statusSource: .stateFile, updatedAt: Date(), capabilities: [.readTranscript]
    )
    await source.add(row, transcript: [(.assistant, "A")])
    await registry.register(source)
    await registry.refreshAll()
    let output = Outbox()
    let poll = Task {
      defer { output.finish() }
      await SubscriptionStreams.transcript(
        "zmx:terminal",
        registry: registry,
        outbox: output,
        interval: .milliseconds(10)
      )
    }
    let timeout = Task {
      try await Task.sleep(for: .seconds(5))
      output.finish()
    }
    defer { poll.cancel(); timeout.cancel() }
    func texts(_ frame: ServerFrame?) -> [String]? {
      guard case let .transcript(id, entries, replace) = frame, id == "zmx:terminal", replace else { return nil }
      return entries.map(\.text)
    }
    #expect(await texts(output.nextFrame()) == ["A"])
    row.capabilities = []
    await source.add(row)
    await registry.refreshAll()
    #expect(await texts(output.nextFrame()) == [])
    row.capabilities = [.readTranscript]
    await source.add(row, transcript: [(.assistant, "B")])
    await registry.refreshAll()
    guard case let .transcript(id, entries, _) = await output.nextFrame() else {
      Issue.record("Missing resumed transcript")
      return
    }
    #expect(id == "zmx:terminal" && entries.map(\.text) == ["B"])
  }
}

extension CodexResumeTests {
  @Test func stoppedSiblingWithLowerPIDCannotClaimTheTerminal() {
    let table = ProcessTable(psOutput: "100 1 login\n101 100 zsh\n201 101 codex\n202 101 codex")
    let active = AgentProcessFinder.find(root: 100, in: table) { pid, shell in shell == 101 && pid == 202 }
    #expect(active.shellPid == 101 && active.agentPid == 202)
    #expect(AgentProcessFinder.find(root: 100, in: table) { _, _ in nil }.agentPid == nil)
    #expect(AgentProcessFinder.find(root: 100, in: table) { _, _ in false }.agentPid == nil)
  }

  @Test func onlyWritableRegularFilesCountAndAmbiguousWritersStayUnknown() async throws {
    let home = try AgentHome.make()
    defer { home.cleanup() }
    let a = try rollout(home, id: threadA, initial: true)
    let b = try rollout(home, id: threadB, initial: false)
    let records = "p80\0\nf8\0ar\0tREG\0n" + a.path + "\0\nf9\0aw\0tREG\0n" + b.path + "\0\n"
    #expect(CodexTerminalProcess.paths(in: Data(records.utf8)) == [80: [b.path]])
    let process = CodexProcess(pid: 80, cwd: AgentHome.codexCwd, startedAt: Date(), resumedThreadID: threadA)
    let codex = home.codex()
    let ambiguous = await codex.enrich(processes: [process], writablePaths: [80: [a.path, b.path]])
    #expect(ambiguous[80]?.agentSessionID == nil)
    let resumed = await codex.enrich(processes: [process], writablePaths: [80: [b.path]])
    #expect(resumed[80]?.agentSessionID == threadB)
  }
}
