import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct CodexTUIChatTests {
  final class Binding: Sendable {
    let thread = Mutex(AgentHome.threadID)
    let listeners = Mutex<Set<UInt16>>([49152])
    let onInventory = Mutex<@Sendable () -> Void>({})
    let onScreen = Mutex<@Sendable () -> Void>({})
  }

  final class World: Sendable {
    let home: AgentHome
    let source: ZmxSource
    let transport: ZmxFixtureTransport
    let binding: Binding

    init() throws {
      let fixture = try AgentHome.make()
      home = fixture
      _ = try fixture.temp.write("codex/thread-writer-locks/example.lock", "")
      _ = try CodexResumeTests().rollout(fixture, id: CodexTUIBindingTests.sibling, initial: false)
      let state = Binding()
      let runner = FakeCommandRunner { request in
        if request.executable == ZmxConformance.zmx {
          switch request.arguments.first {
          case "version": return .ok("zmx\t\t0.8.1\nsocket_dir\t/fixture")
          case "ls": return .ok(ZmxConformance.list)
          case "history":
            state.onScreen.withLock { $0 }()
            return .ok("Codex ready")
          default: return nil
          }
        }
        if request.arguments.first == "-axo" {
          return .ok(ZmxConformance.processes)
        }
        return fixture.respondCommon(request)
      }
      var config = CodexEnricher.Configuration(baseDirectory: fixture.codexDirectory)
      config.tuiListeners = { pid in pid == AgentHome.codexPid ? state.listeners.withLock { $0 } : [] }
      config.tuiInventory = { _ in
        state.onInventory.withLock { $0 }()
        return .init(ports: [49152: .connected(state.thread.withLock { $0 })])
      }
      let transport = ZmxFixtureTransport()
      self.transport = transport
      source = ZmxConformance.makeSource(
        home: fixture, runner: runner, transport: transport, codex: CodexEnricher(configuration: config)
      )
      binding = state
    }

    func open() async throws -> SessionSummary {
      try #require(try await source.discover().first { $0.id.hasPrefix("zmx:supa-codex~") })
    }
  }

  @Test func verifiedChatOpensTheRootAndSendsToThatTerminalOnly() async throws {
    let world = try World()
    defer { world.home.cleanup() }
    let row = try await world.open()
    #expect(row.agentSessionID == AgentHome.threadID && row.codexConversationScope == nil)
    #expect(row.capabilities.contains([.readTranscript, .sendText]))
    #expect(try await !world.source.transcript(sessionID: row.id, limit: 8).isEmpty)
    #expect(world.transport.writes.isEmpty)
    try await world.source.send(text: "Fixture reply", sessionID: row.id)
    #expect(world.transport.writes == [
      PtyWrite(target: "supa-codex", bytes: "\u{1B}[200~Fixture reply\u{1B}[201~"),
      PtyWrite(target: "supa-codex", bytes: "\r"),
    ])
  }

  @Test func changedThreadOrListenerRefusesSendBeforeAndAfterRediscovery() async throws {
    let world = try World()
    defer { world.home.cleanup() }
    let row = try await world.open()
    world.binding.thread.withLock { $0 = CodexTUIBindingTests.sibling }
    await #expect(throws: SourceError.stalePrompt) { try await world.source.send(text: "stale", sessionID: row.id) }
    let replacement = try await world.open()
    #expect(replacement.id != row.id && replacement.agentSessionID == CodexTUIBindingTests.sibling)
    await #expect(throws: SourceError.stalePrompt) { try await world.source.send(text: "stale", sessionID: row.id) }
    world.binding.listeners.withLock { $0 = [49153] }
    let revoked = try await world.open()
    #expect(revoked.id != row.id && revoked.codexConversationScope != nil && !revoked.capabilities.contains(.sendText))
    await #expect(throws: SourceError.stalePrompt) { try await world.source.send(text: "stale", sessionID: row.id) }
    #expect(world.transport.writes.isEmpty)
  }

  @Test(arguments: [1, 2]) func switchDuringScreenReadPreventsThatWrite(_ switchAt: Int) async throws {
    let world = try World()
    defer { world.home.cleanup() }
    let row = try await world.open()
    let reads = Mutex(0)
    world.binding.onScreen.withLock { callback in
      callback = { [binding = world.binding] in
        let count = reads.withLock { $0 += 1; return $0 }
        if count == switchAt {
          binding.thread.withLock { $0 = CodexTUIBindingTests.sibling }
        }
      }
    }
    defer { world.binding.onScreen.withLock { $0 = {} } }
    await #expect(throws: SourceError.stalePrompt) { try await world.source.send(text: "fixture", sessionID: row.id) }
    let paste = PtyWrite(target: "supa-codex", bytes: "\u{1B}[200~fixture\u{1B}[201~")
    #expect(world.transport.writes == (switchAt == 1 ? [] : [paste]))
  }

  @Test(arguments: [1, 2]) func permissionAppearingDuringIdentityFetchStopsThatWrite(_ blockAt: Int) async throws {
    let world = try World()
    defer { world.home.cleanup() }
    let row = try await world.open()
    let reads = Mutex(0)
    world.binding.onScreen.withLock { $0 = { reads.withLock { $0 += 1 } } }
    world.binding.onInventory.withLock { callback in
      callback = { [transport = world.transport] in
        if reads.withLock({ $0 }) == blockAt {
          transport.finalScreen.withLock { $0 = "Would you like to run the following command?\n$ pwd\n1. Yes\n2. No" }
        }
      }
    }
    let expected = blockAt == 1 ? TerminalInputCheck.unavailable : TerminalInputCheck.partial
    await #expect(throws: expected) { try await world.source.send(text: "fixture", sessionID: row.id) }
    let paste = PtyWrite(target: "supa-codex", bytes: "\u{1B}[200~fixture\u{1B}[201~")
    #expect(world.transport.writes == (blockAt == 1 ? [] : [paste]))
  }
}
