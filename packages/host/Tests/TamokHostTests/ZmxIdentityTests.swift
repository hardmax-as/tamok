import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct ZmxIdentityTests {
  @Test func aNewKernelBirthOrBootInvalidatesAnOtherwiseIdenticalSelection() throws {
    let entry = try #require(ZmxParsers.list(ZmxSourceTests.zmxList).first)
    let original = try #require(ZmxProcessIdentity.identifier(entry, boot: "boot A", seconds: 20, micros: 34))
    #expect(ZmxProcessIdentity.identifier(entry, boot: "boot A", seconds: 20, micros: 34) == original)
    #expect(ZmxProcessIdentity.identifier(entry, boot: "boot A", seconds: 20, micros: 35) != original)
    #expect(ZmxProcessIdentity.identifier(entry, boot: "boot B", seconds: 20, micros: 34) != original)
  }

  @Test func theTestProcessHasAStableKernelIdentity() throws {
    var entry = try #require(ZmxParsers.list(ZmxSourceTests.zmxList).first)
    entry.pid = getpid()
    let instance = try #require(ZmxProcessIdentity.instance(entry))
    #expect(ZmxProcessIdentity.instance(entry) == instance)
  }

  @Test func anUnverifiableSessionRemainsVisibleAndReadOnly() async throws {
    let world = try ZmxSourceTests.makeWorld { request in
      guard request.arguments == ["ls"] else { return nil }
      return .ok(ZmxSourceTests.zmxList.replacingOccurrences(of: "created=1795800000", with: "created="))
    }
    defer { world.temp.cleanup() }
    let row = try #require(try await world.source.discover().first)
    #expect(row.terminalInstance == nil && row.capabilities.contains(.readScreen))
    #expect(row.capabilities.isDisjoint(with: [.sendText, .sendKeys, .answerPermission]))
    #expect(try await world.source.discover().first?.id == row.id)
    await #expect(throws: SourceError.stalePrompt) { try await world.source.send(key: .enter, sessionID: row.id) }
    #expect(world.transport.writes.isEmpty)
  }

  @Test func replacementInvalidatesSelectionAcrossRegistryRefresh() async throws {
    let changed = Mutex(false)
    let world = try ZmxSourceTests.makeWorld { request in
      guard changed.withLock({ $0 }) else { return nil }
      if request.arguments == ["ls"] {
        return .ok(ZmxSourceTests.zmxList.replacingOccurrences(of: "pid=10001", with: "pid=10101"))
      }
      // The replacement terminal is a live process with its own client tree.
      guard request.executable == "/bin/ps", request.arguments.first == "-axo" else { return nil }
      return .ok(ZmxSourceTests.psSnapshot.replacingOccurrences(of: "10001", with: "10101"))
    }
    defer { world.temp.cleanup() }
    let registry = SessionRegistry()
    await registry.register(world.source)
    await registry.refreshAll()
    let old = try #require(await registry.sessions.first { $0.id.hasPrefix("zmx:supa-claude~") })
    changed.withLock { $0 = true }
    await registry.refreshAll()
    let current = try #require(await registry.sessions.first { $0.id.hasPrefix("zmx:supa-claude~") })
    #expect(old.id != current.id)
    for stale in [old.id, "zmx:supa-claude"] {
      await #expect(throws: SourceError.self) { try await registry.send(text: "fixture", sessionID: stale) }
      await #expect(throws: SourceError.self) { try await world.source.send(key: .enter, sessionID: stale) }
    }
    #expect(world.transport.writes.isEmpty)
    try await registry.send(key: .enter, sessionID: current.id)
    #expect(world.transport.writes.count == 1)
  }

  @Test func replacementDuringInterruptAndReconnectReceivesNoFollowUp() async throws {
    let changed = Mutex(false)
    let world = try ZmxSourceTests.makeWorld { request in
      guard request.arguments == ["ls"], changed.withLock({ $0 }) else { return nil }
      return .ok(ZmxSourceTests.zmxList.replacingOccurrences(of: "pid=10001", with: "pid=10101"))
    }
    defer { world.temp.cleanup() }
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let registry = host.runtime.registry
    await registry.add(world.source)
    let old = try #require(await registry.sessions.first { $0.id.hasPrefix("zmx:supa-claude~") })
    try #require(old.state == .working)
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()
    world.transport.state.withLock { $0.onInput = { changed.withLock { $0 = true } } }
    try await client.send(.interruptAndSend(requestId: "interrupt", sessionId: old.id, text: "follow up"))
    #expect(try await client.receive { $0.writeResult("interrupt") } != nil)
    let reconnected = host.connect(token: device.token)
    defer { reconnected.close() }
    try await reconnected.hello(deviceId: device.deviceId)
    _ = try await reconnected.receive()
    try await reconnected.send(.sendText(requestId: "new", sessionId: old.id, text: "old draft"))
    #expect(try await reconnected.receive { $0.writeResult("new") } != nil)
    #expect(world.transport.writes == [PtyWrite(target: "supa-claude", bytes: "\u{1B}")])
  }

  @Test func replacementBeforeRediscoveryCannotReceiveAKey() async throws {
    let world = try ZmxSourceTests.makeWorld()
    defer { world.temp.cleanup() }
    let selected = try await world.selection("supa-claude")
    world.transport.state.withLock { $0.children["supa-claude"] = 10101 }
    await #expect(throws: SourceError.stalePrompt) {
      try await world.source.send(key: .enter, sessionID: selected)
    }
    #expect(world.transport.writes.isEmpty)
    #expect(world.runner.requests(ZmxSourceTests.zmx, ["send"]).isEmpty)
  }

  @Test func heldPromptDoesNotFollowAReusedTerminalName() async throws {
    let world = try ZmxSourceTests.makeWorld()
    defer { world.temp.cleanup() }
    let broker = PermissionBroker(timeout: .seconds(5))
    let registry = SessionRegistry(broker: broker)
    await registry.register(world.source)
    await registry.start()
    defer { Task { await registry.stop() } }
    let row = try #require(await registry.sessions.first { $0.id.hasPrefix("zmx:supa-claude~") })
    let hook = try ClaudePermissionHook.parse(hookFixture("permission-request-bash"))
    let pending = Task { await broker.hold(hook, zmxSession: "supa-claude") }
    defer { pending.cancel() }
    try await eventually { await registry.session("hook:" + hook.sessionID)?.state == .needsYou(reason: .permission) }
    #expect(await registry.session(row.id)?.pendingPermission == nil)
  }

  @Test func peerReplacementAfterPasteReceivesNoEnter() async throws {
    let world = try ZmxSourceTests.makeWorld()
    defer { world.temp.cleanup() }
    let selected = try await world.selection("supa-claude")
    world.transport.state.withLock { $0.replaceAfterInput = true }
    await #expect(throws: SourceError.stalePrompt) {
      try await world.source.send(text: "fixture", sessionID: selected)
    }
    #expect(world.transport.writes == [PtyWrite(target: "supa-claude", bytes: "\u{1B}[200~fixture\u{1B}[201~")])
    #expect(world.runner.requests(ZmxSourceTests.zmx, ["send"]).isEmpty)
  }
}
