import Foundation
import Synchronization
@testable import TamokHost
import TamokProtocol
import Testing

/// Live typing (TAM-133) in the zmx adapter, with a fake runner and the fixture transport (nothing real is typed).
/// A live edit goes through the checks every zmx write uses: the selected generation, the verified instance, one
/// verified peer, and the composer grammar.
@Suite(.timeLimit(.minutes(5)))
struct LiveDraftZmxTests {
  static let dialog = """
    Do you want to proceed?
  ❯ 1. Yes
    2. Yes, and don't ask again
    3. No
  """
  static let edit = LiveDraftEdit(deleteCount: 0, insert: "x")

  @Test func onlyVerifiedAgentSessionsTakeLiveTyping() async throws {
    let world = try ZmxSourceTests.makeWorld()
    defer { world.temp.cleanup() }
    let live = try await world.source.discover().filter { $0.capabilities.contains(.liveDraft) }
    #expect(live.map { String($0.id.prefix { $0 != "~" }) } == ["zmx:supa-claude", "zmx:supa-codex"])
    #expect(live.allSatisfy { $0.capabilities.contains(.sendKeys) && $0.terminalInstance != nil })
  }

  @Test func anUnverifiableTerminalTakesNoLiveTyping() async throws {
    let world = try ZmxSourceTests.makeWorld { request in
      guard request.arguments == ["ls"] else { return nil }
      return .ok(ZmxSourceTests.zmxList.replacingOccurrences(of: "created=1795800000", with: "created="))
    }
    defer { world.temp.cleanup() }
    let row = try #require(try await world.source.discover().first)
    #expect(!row.capabilities.contains(.liveDraft) && row.terminalInstance == nil)
    await #expect(throws: LiveDraftRefusal.stale) {
      try await world.source.typeLiveDraft(Self.edit, enter: true, sessionID: row.id, instance: UUID())
    }
    #expect(world.transport.writes.isEmpty)
  }

  @Test func backspacesAndTextGoAsOneInputWithoutEnter() async throws {
    let world = try ZmxSourceTests.makeWorld()
    defer { world.temp.cleanup() }
    let (id, instance) = try await selection(world, "supa-claude")
    try await world.source.typeLiveDraft(
      LiveDraftEdit(deleteCount: 2, insert: "ck"), enter: false, sessionID: id, instance: instance
    )
    #expect(world.transport.writes == [PtyWrite(target: "supa-claude", bytes: "\u{7F}\u{7F}ck")])
    #expect(world.runner.requests(ZmxSourceTests.zmx, ["send"]).isEmpty, "only the verified peer is written to")
    let reads = world.runner.requests(ZmxSourceTests.zmx, ["history"]).map(\.arguments)
    #expect(reads.contains(["history", "supa-claude", "--screen"]), "the screen is read right before typing")
  }

  @Test func sendAddsEnterAsASeparateWrite() async throws {
    let world = try ZmxSourceTests.makeWorld()
    defer { world.temp.cleanup() }
    let (id, instance) = try await selection(world, "supa-codex")
    try await world.source.typeLiveDraft(
      LiveDraftEdit(deleteCount: 0, insert: "go"), enter: true, sessionID: id, instance: instance
    )
    try await world.source.typeLiveDraft(
      LiveDraftEdit(deleteCount: 0, insert: ""), enter: true, sessionID: id, instance: instance
    )
    #expect(world.transport.writes.map(\.bytes) == ["go", "\r", "\r"])
  }

  /// The selection rules of other writes bind drafts: the old generation, a legacy id without one, or another
  /// instance types nothing, before or after the replacement is discovered.
  @Test func aDraftForAReplacedTerminalTypesNothing() async throws {
    let changed = Mutex(false)
    let world = try ZmxSourceTests.makeWorld { request in
      guard changed.withLock({ $0 }) else { return nil }
      if request.arguments == ["ls"] {
        return .ok(ZmxSourceTests.zmxList.replacingOccurrences(of: "pid=10001", with: "pid=10101"))
      }
      guard request.executable == "/bin/ps", request.arguments.first == "-axo" else { return nil }
      return .ok(ZmxSourceTests.psSnapshot.replacingOccurrences(of: "10001", with: "10101"))
    }
    defer { world.temp.cleanup() }
    let (old, instance) = try await selection(world, "supa-claude")
    changed.withLock { $0 = true }
    let (current, replacement) = try await selection(world, "supa-claude")
    #expect(old != current && instance != replacement)
    for (id, terminal) in [(old, instance), (old, replacement), (current, instance), ("zmx:supa-claude", replacement)] {
      await #expect(throws: LiveDraftRefusal.stale) {
        try await world.source.typeLiveDraft(Self.edit, enter: true, sessionID: id, instance: terminal)
      }
    }
    #expect(world.transport.writes.isEmpty)
    try await world.source.typeLiveDraft(Self.edit, enter: false, sessionID: current, instance: replacement)
    #expect(world.transport.writes == [PtyWrite(target: "supa-claude", bytes: "x")])
  }

  @Test func aTerminalReplacedBeforeRediscoveryTypesNothing() async throws {
    let world = try ZmxSourceTests.makeWorld()
    defer { world.temp.cleanup() }
    let (id, instance) = try await selection(world, "supa-claude")
    world.transport.state.withLock { $0.children["supa-claude"] = 10101 }
    await #expect(throws: LiveDraftRefusal.stale) {
      try await world.source.typeLiveDraft(Self.edit, enter: true, sessionID: id, instance: instance)
    }
    #expect(world.transport.writes.isEmpty)
    #expect(world.runner.requests(ZmxSourceTests.zmx, ["send"]).isEmpty)
  }

  @Test func aPeerReplacedAfterTheTextReceivesNoEnter() async throws {
    let world = try ZmxSourceTests.makeWorld()
    defer { world.temp.cleanup() }
    let (id, instance) = try await selection(world, "supa-claude")
    world.transport.state.withLock { $0.replaceAfterInput = true }
    await #expect(throws: WireError(
      code: .refused, message: "Draft editing keys were sent. Check the session before sending again.",
      noSessionInput: false
    )) {
      try await world.source.typeLiveDraft(
        LiveDraftEdit(deleteCount: 0, insert: "go"), enter: true, sessionID: id, instance: instance
      )
    }
    #expect(world.transport.writes == [PtyWrite(target: "supa-claude", bytes: "go")])
  }

  /// The composer grammar binds drafts too: whatever reaches the source, no control, line break, tab, paste marker,
  /// combining mark or emoji is typed live.
  @Test func textOutsideTheLiveGrammarTypesNothing() async throws {
    let world = try ZmxSourceTests.makeWorld()
    defer { world.temp.cleanup() }
    let (id, instance) = try await selection(world, "supa-claude")
    let inserts = ["\n", "a\rb", "\t", "\u{1B}[201~", "\u{0}", "\u{7F}", "\u{9B}", "e\u{301}", "👍"]
    var edits = inserts.map { LiveDraftEdit(deleteCount: 0, insert: $0) }
    edits.append(LiveDraftEdit(deleteCount: -1, insert: ""))
    edits.append(LiveDraftEdit(deleteCount: 0, insert: String(repeating: "a", count: 201)))
    for edit in edits {
      await #expect(throws: LiveDraftRefusal.notTypeable) {
        try await world.source.typeLiveDraft(edit, enter: true, sessionID: id, instance: instance)
      }
    }
    #expect(world.transport.writes.isEmpty)
  }

  @Test func aDialogOnTheScreenTypesNothing() async throws {
    let world = try ZmxSourceTests.makeWorld(screens: ["supa-claude": Self.dialog])
    defer { world.temp.cleanup() }
    let (id, instance) = try await selection(world, "supa-claude")
    await #expect(throws: TerminalInputCheck.unavailable) {
      try await world.source.typeLiveDraft(
        LiveDraftEdit(deleteCount: 0, insert: "1"), enter: false, sessionID: id, instance: instance
      )
    }
    #expect(world.transport.writes.isEmpty)
  }

  @Test func anUnreadableScreenTypesNothing() async throws {
    let world = try ZmxSourceTests.makeWorld { request in
      request.arguments.first == "history" && !request.arguments.contains("--vt")
        ? CommandResult(status: 1, stdout: Data()) : nil
    }
    defer { world.temp.cleanup() }
    let (id, instance) = try await selection(world, "supa-claude")
    await #expect(throws: TerminalInputCheck.unavailable) {
      try await world.source.typeLiveDraft(Self.edit, enter: false, sessionID: id, instance: instance)
    }
    #expect(world.transport.writes.isEmpty)
  }

  /// A capture cut at the byte cap keeps the top of the screen. A dialog at the bottom is then outside the retained
  /// bytes, and finding none in what is left proves nothing, so the edit types nothing.
  @Test func aCappedScreenWithTheDialogPastTheCapTypesNothing() async throws {
    let line = "build output\n"
    let screen = String(repeating: line, count: WireLimits.maxScreenBytes / line.utf8.count + 1) + Self.dialog
    let retained = try #require(String(bytes: Data(screen.utf8).prefix(WireLimits.maxScreenBytes), encoding: .utf8))
    try #require(ScreenDialog.parse(screen) != nil && ScreenDialog.parse(retained) == nil)
    let world = try ZmxSourceTests.makeWorld(screens: ["supa-claude": screen])
    defer { world.temp.cleanup() }
    let (id, instance) = try await selection(world, "supa-claude")
    await #expect(throws: TerminalInputCheck.unavailable) {
      try await world.source.typeLiveDraft(Self.edit, enter: true, sessionID: id, instance: instance)
    }
    #expect(world.transport.writes.isEmpty)
    let read = try #require(world.runner.requests(ZmxSourceTests.zmx, ["history", "supa-claude", "--screen"]).last)
    #expect(read.maxOutputBytes == WireLimits.maxScreenBytes, "the fake runner cuts the capture like the real one")
  }

  @Test func aPlainShellOrAMissingSessionTypesNothing() async throws {
    let world = try ZmxSourceTests.makeWorld()
    defer { world.temp.cleanup() }
    let (plain, instance) = try await selection(world, "plain")
    await #expect(throws: LiveDraftRefusal.unsupported) {
      try await world.source.typeLiveDraft(Self.edit, enter: false, sessionID: plain, instance: instance)
    }
    await #expect(throws: LiveDraftRefusal.stale) {
      try await world.source.typeLiveDraft(
        Self.edit, enter: false, sessionID: "zmx:gone~\(instance.uuidString)", instance: instance
      )
    }
    #expect(world.transport.writes.isEmpty)
  }

  /// End to end: a draft frame and Send for a zmx terminal replaced since the phone selected it are refused, nothing
  /// reaches either terminal, and the replacement takes the next draft under its own selection.
  @Test func draftFramesForAReplacedZmxTerminalAreRefused() async throws {
    let changed = Mutex(false)
    let world = try ZmxSourceTests.makeWorld { request in
      guard changed.withLock({ $0 }) else { return nil }
      if request.arguments == ["ls"] {
        return .ok(ZmxSourceTests.zmxList.replacingOccurrences(of: "pid=10001", with: "pid=10101"))
      }
      guard request.executable == "/bin/ps", request.arguments.first == "-axo" else { return nil }
      return .ok(ZmxSourceTests.psSnapshot.replacingOccurrences(of: "10001", with: "10101"))
    }
    defer { world.temp.cleanup() }
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let registry = host.runtime.registry
    await registry.add(world.source)
    let old = try #require(await registry.sessions.first { $0.id.hasPrefix("zmx:supa-claude~") })
    let instance = try #require(old.terminalInstance)
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()
    changed.withLock { $0 = true }
    await registry.refreshAll()
    let current = try #require(await registry.sessions.first { $0.id.hasPrefix("zmx:supa-claude~") })
    let replacement = try #require(current.terminalInstance)
    try #require(current.id != old.id && replacement != instance)

    let stale = LiveDraft(id: UUID(), instance: instance, seq: 1, text: "Old")
    try await client.send(.liveDraft(requestId: "old", sessionId: old.id, draft: stale))
    let refused: WireError? = try await client.receive { $0.writeResult("old") }
    #expect(refused?.noSessionInput == true)
    let moved = LiveDraft(id: UUID(), instance: instance, seq: 1, text: "Old")
    try await client.send(.liveDraft(requestId: "moved", sessionId: current.id, draft: moved))
    #expect(try await client.receive { $0.writeResult("moved") } == LiveDraftRefusal.stale)
    try await client.send(.submitLiveDraft(
      requestId: "send", sessionId: old.id, draft: LiveDraft(id: stale.id, instance: instance, seq: 2, text: "Old"),
      typed: true, interrupt: false
    ))
    #expect(try await client.receive { $0.writeResult("send") } != nil)
    #expect(world.transport.writes.isEmpty)

    let fresh = LiveDraft(id: UUID(), instance: replacement, seq: 1, text: "New")
    try await client.send(.liveDraft(requestId: "new", sessionId: current.id, draft: fresh))
    #expect(try await client.receive { $0.writeResult("new") } == nil)
    #expect(world.transport.writes == [PtyWrite(target: "supa-claude", bytes: "New")])
  }

  private func selection(_ world: ZmxSourceTests.World, _ name: String) async throws -> (String, UUID) {
    let row = try #require(try await world.source.discover().first { $0.id.hasPrefix("zmx:" + name + "~") })
    return try (row.id, #require(row.terminalInstance))
  }
}

@Suite(.timeLimit(.minutes(5)))
struct LiveDraftStoreTests {
  let session = "zmx:a"
  let instance = UUID()
  let id = UUID()

  func draft(_ seq: UInt64, _ text: String, id: UUID? = nil) -> LiveDraft {
    LiveDraft(id: id ?? self.id, instance: instance, seq: seq, text: text)
  }

  @Test func eachEditTypesOnlyTheDifferenceFromWhatWasTyped() async throws {
    let store = LiveDraftStore()
    let first = try await store.begin(draft(1, "Hello"), device: "phone", session: session)
    #expect(first == .init(edit: LiveDraftEdit(deleteCount: 0, insert: "Hello"), typed: "Hello"))
    await store.finish(session: session, draft: draft(1, "Hello"), outcome: .typed)
    let second = try await store.begin(draft(2, "Help"), device: "phone", session: session)
    #expect(second.edit == LiveDraftEdit(deleteCount: 2, insert: "p"))
  }

  @Test func aRefusedEditUsesItsSeqButTypesNothing() async throws {
    let store = LiveDraftStore()
    _ = try await store.begin(draft(1, "abc"), device: "phone", session: session)
    await store.finish(session: session, draft: draft(1, "abc"), outcome: .refused)
    #expect(await store.entry(session: session)?.typed == "")
    await #expect(throws: LiveDraftRefusal.stale) {
      try await store.begin(draft(1, "abc"), device: "phone", session: session)
    }
    let next = try await store.begin(draft(2, "abc"), device: "phone", session: session)
    #expect(next.edit.insert == "abc")
  }

  /// A failure mid-write leaves the input line unknown: the host forgets the draft rather than guess.
  @Test func anUncertainWriteForgetsTheDraft() async throws {
    let store = LiveDraftStore()
    _ = try await store.begin(draft(1, "abc"), device: "phone", session: session)
    await store.finish(session: session, draft: draft(1, "abc"), outcome: .uncertain)
    #expect(await store.entry(session: session) == nil)
    await #expect(throws: LiveDraftRefusal.unknownDraft) {
      try await store.begin(draft(2, "abcd"), device: "phone", session: session)
    }
    #expect(try await store.beginSubmit(draft(3, "abcd"), device: "phone", session: session) == nil)
  }

  @Test func oneEditAtATimePerSession() async throws {
    let store = LiveDraftStore()
    _ = try await store.begin(draft(1, "a"), device: "phone", session: session)
    await #expect(throws: LiveDraftRefusal.rateLimited) {
      try await store.begin(draft(2, "ab"), device: "phone", session: session)
    }
    await #expect(throws: LiveDraftRefusal.rateLimited) {
      try await store.beginSubmit(draft(2, "ab"), device: "phone", session: session)
    }
  }

  @Test func theRateLimitIsPerDeviceAndSession() async throws {
    let store = LiveDraftStore(limiter: RateLimiter(limit: 2, window: .seconds(2)))
    let start = ContinuousClock.now
    for seq in 1 ... 2 {
      let edit = draft(UInt64(seq), String(repeating: "a", count: seq))
      _ = try await store.begin(edit, device: "phone", session: session, now: start)
      await store.finish(session: session, draft: edit, outcome: .typed, now: start)
    }
    await #expect(throws: LiveDraftRefusal.rateLimited) {
      try await store.begin(draft(3, "aaa"), device: "phone", session: session, now: start)
    }
    _ = try await store.begin(draft(3, "aaa"), device: "phone", session: session, now: start + .seconds(3))
  }

  @Test func anotherDevicesDraftBlocksOnlyWhileRecentAndTyped() async throws {
    let store = LiveDraftStore()
    let start = ContinuousClock.now
    _ = try await store.begin(draft(1, "mine"), device: "phone", session: session, now: start)
    await store.finish(session: session, draft: draft(1, "mine"), outcome: .typed, now: start)
    let other = draft(1, "yours", id: UUID())
    await #expect(throws: LiveDraftRefusal.otherDevice) {
      try await store.begin(other, device: "ipad", session: session, now: start + .seconds(10))
    }
    let later = try await store.begin(other, device: "ipad", session: session, now: start + .seconds(61))
    #expect(later.edit.insert == "yours")
  }

  @Test func sendReturnsWhatTheDraftTypedAndForgetsItWhenDelivered() async throws {
    let store = LiveDraftStore()
    _ = try await store.begin(draft(1, "Hi\nthere"), device: "phone", session: session)
    await store.finish(session: session, draft: draft(1, "Hi\nthere"), outcome: .typed)
    #expect(try await store.beginSubmit(draft(2, "Hi\nthere"), device: "phone", session: session) == "Hi")
    await store.endSubmit(session: session, draft: draft(2, "Hi\nthere"), remaining: "")
    #expect(await store.entry(session: session)?.typed == "")
    #expect(try await store.beginSubmit(draft(3, "Hi\nthere"), device: "phone", session: session) == "")
    await store.endSubmit(session: session, draft: draft(3, "Hi\nthere"), remaining: nil)
    #expect(await store.entry(session: session) == nil)
    #expect(try await store.beginSubmit(draft(4, "x"), device: "ipad", session: session) == nil)
  }

  @Test func idleDraftsExpireAndRevokedDevicesAreForgotten() async throws {
    let store = LiveDraftStore()
    let start = ContinuousClock.now
    _ = try await store.begin(draft(1, "old"), device: "phone", session: session, now: start)
    await store.finish(session: session, draft: draft(1, "old"), outcome: .typed, now: start)
    await store.forget(device: "phone")
    #expect(await store.entry(session: session) == nil)
    _ = try await store.begin(draft(1, "old"), device: "phone", session: "zmx:b", now: start)
    await store.finish(session: "zmx:b", draft: draft(1, "old"), outcome: .typed, now: start)
    #expect(try await store.beginSubmit(
      draft(2, "old"), device: "phone", session: "zmx:b", now: start + LiveDraftStore.idleLifetime
    ) == nil)
  }
}
