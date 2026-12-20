import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct SessionRegistryTests {
  func makeRegistry(broker: PermissionBroker? = nil) async -> (SessionRegistry, FixtureSource) {
    let source = FixtureSource(id: "fixture")
    await source.seedDemo()
    let registry = SessionRegistry(broker: broker, refreshInterval: .seconds(60), startSeq: 1000)
    await registry.register(source)
    await registry.start()
    return (registry, source)
  }

  @Test func prefixesIdsWithTheSourceAndRoutesWritesBack() async throws {
    let (registry, source) = await makeRegistry()
    defer { Task { await registry.stop() } }
    let ids = await registry.sessions.map(\.id).sorted()
    #expect(ids == ["fixture:auth", "fixture:docs", "fixture:tests"])

    try await registry.send(text: "hello", sessionID: "fixture:auth")
    #expect(await source.recordedWrites == [.text(sessionID: "auth", text: "hello")])
    await #expect(throws: SourceError.unknownSession("nope")) {
      try await registry.send(text: "x", sessionID: "nope")
    }
  }

  @Test func aReceiptOnlyConfirmsRefusalBeforeTheSourceIsCalled() async throws {
    let source = FixtureSource()
    let session = FixtureDemo.docs(source: source.id, now: .now).session
    await source.add(session)
    let registry = SessionRegistry()
    await registry.register(source)
    await registry.refreshAll()

    // Leave the discovered route in place while the source forgets the session.
    await source.reset()
    let id = "fixture:\(session.id)"
    await #expect(throws: SourceError.unknownSession(session.id)) {
      try await registry.send(text: "Once", sessionID: id, forReceipt: true)
    }

    var readOnly = session
    readOnly.capabilities.remove(.sendText)
    await source.add(readOnly)
    await registry.refreshAll()
    let refusal = WireError(code: .notSupported, message: "This session does not support that", noSessionInput: true)
    await #expect(throws: refusal) {
      try await registry.send(text: "Once", sessionID: id, forReceipt: true)
    }
    // The permission guard from full approvals runs before routing, also for receipt-bearing sends.
    let pending = FixtureDemo.tests(source: source.id, now: .now).session
    await source.add(pending)
    await registry.refreshAll()
    let permission = WireError(
      code: .refused,
      message: "Review the pending permission request on its card or on the Mac.",
      noSessionInput: true
    )
    await #expect(throws: permission) {
      try await registry.send(text: "Once", sessionID: "fixture:\(pending.id)", forReceipt: true)
    }
    #expect(await source.recordedWrites.isEmpty)
  }

  @Test func connectReturnsASnapshotOrTheMissedDeltas() async throws {
    let (registry, source) = await makeRegistry()
    defer { Task { await registry.stop() } }
    let first = await registry.connect(lastSeq: nil)
    guard case let .snapshot(seq, sessions) = first.initial.first else {
      Issue.record("expected a snapshot")
      return
    }
    #expect(sessions.count == 3)
    await registry.disconnect(first.id)

    try await source.send(key: .ctrlC, sessionID: "auth")
    await registry.refresh(sourceID: "fixture")
    let resumed = await registry.connect(lastSeq: seq)
    #expect(resumed.initial.count == 1)
    guard case let .sessionUpdated(newSeq, session) = resumed.initial.first else {
      Issue.record("expected one delta")
      return
    }
    #expect(newSeq == seq + 1)
    #expect(session.id == "fixture:auth")
    #expect(session.state == .idle)

    let stale = await registry.connect(lastSeq: 5)
    #expect(stale.initial.first?.seq == newSeq)
    if case .snapshot = stale.initial.first {} else {
      Issue.record("expected a snapshot for an unknown seq")
    }
  }

  @Test func hookPermissionRequiresAnExactNativeIdentityOrMakesAHookSession() async throws {
    let broker = PermissionBroker(timeout: .seconds(30))
    let (registry, source) = await makeRegistry(broker: broker)
    defer { Task { await registry.stop() } }
    let hook = try ClaudePermissionHook.parse(hookFixture("permission-request-bash"))

    var identified = FixtureDemo.auth(source: "fixture", now: Date()).session
    identified.agentSessionID = hook.sessionID
    await source.add(identified)
    await registry.refreshAll()
    let matched = Task { await broker.hold(hook, zmxSession: "auth") }
    try await eventually { await registry.session("fixture:auth")?.pendingPermission != nil }
    let auth = try #require(await registry.session("fixture:auth"))
    #expect(auth.state == .needsYou(reason: .permission))
    #expect(auth.statusSource == .hook)

    identified.agentSessionID = nil
    let screen = try Fixture.text("synthetic/screens/claude-permission-boxed.txt")
    await source.add(identified, screen: screen)
    await registry.refreshAll()
    let unidentified = try #require(await registry.session(auth.id))
    #expect(unidentified.isPermissionPending && unidentified.pendingPermission == nil)
    #expect(unidentified.agentSessionID == nil && !unidentified.capabilities.contains(.answerPermission))
    #expect(await registry.session("hook:" + hook.sessionID) == nil)
    await #expect(throws: WireError.self) { try await registry.send(key: .enter, sessionID: auth.id) }
    identified.agentSessionID = hook.sessionID
    await source.add(identified)
    await registry.refreshAll()
    #expect(await registry.session(auth.id)?.pendingPermission?.id == auth.pendingPermission?.id)
    await broker.shutdown()
    _ = await matched.value
    try await eventually { await registry.session("fixture:auth")?.pendingPermission == nil }

    let broker2 = PermissionBroker(timeout: .seconds(30))
    let (registry2, _) = await makeRegistry(broker: broker2)
    defer { Task { await registry2.stop() } }
    let unmatched = Task { await broker2.hold(hook, zmxSession: "auth") }
    try await eventually { await registry2.session("hook:abc123") != nil }
    let synthetic = try #require(await registry2.session("hook:abc123"))
    #expect(synthetic.title == "project")
    #expect(synthetic.pendingPermission == nil && synthetic.preview == "Answer in the terminal.")
    #expect(synthetic.capabilities == [.park])
    await broker2.shutdown()
    _ = await unmatched.value
  }

  @Test(arguments: [true, false])
  func anOldPermissionWaitSurvivesDiscoveryWithoutANativeID(sameAgentReturns: Bool) async throws {
    let nativeID = UUID().uuidString
    var row = FixtureDemo.auth(source: "fixture", now: Date()).session
    row.agentSessionID = nativeID
    let source = FixtureSource(sessions: [row])
    let registry = SessionRegistry()
    await registry.register(source)
    await registry.refreshAll()
    await registry.record(HookSignal(
      agentSessionID: nativeID, state: .needsYou(reason: .permission),
      at: Date().addingTimeInterval(-SessionRegistry.hookSessionLifetime - 1)
    ))
    let id = "fixture:auth"
    for scannedID in [nil, nil, sameAgentReturns ? nativeID : UUID().uuidString] {
      row.agentSessionID = scannedID
      await source.add(row)
      await registry.refreshAll()
      let current = try #require(await registry.session(id))
      #expect(current.agentSessionID == scannedID)
      #expect(current.pendingPermission == nil)
      if scannedID == nil || sameAgentReturns {
        #expect(current.isPermissionPending)
        await #expect(throws: WireError.self) { try await registry.send(key: .enter, sessionID: id) }
        #expect(!registry.unpromptedSessions.withLock { $0.contains(id) })
        #expect(await source.recordedWrites.isEmpty)
        #expect(await registry.session("hook:" + nativeID) == nil)
      }
    }
    if sameAgentReturns {
      await registry.record(HookSignal(agentSessionID: nativeID, state: .working, at: Date()))
    }
    try await registry.send(key: .enter, sessionID: id)
    #expect(await source.recordedWrites == [.key(sessionID: "auth", key: .enter)])
  }

  @Test func hookSignalsOverrideOlderAdapterState() async throws {
    let (registry, _) = await makeRegistry()
    defer { Task { await registry.stop() } }
    await registry.record(HookSignal(agentSessionID: "docs", state: .working, at: Date()))
    let docs = try #require(await registry.session("fixture:docs"))
    #expect(docs.state == .working)
    #expect(docs.statusSource == .hook)
  }

  /// TAM-19: a screen-parsed dialog is the fallback. A hook signal from before the dialog opened leaves it;
  /// a newer one wins and takes the dialog with it.
  @Test func newerHookSignalsReplaceAScreenDialogOlderOnesDoNot() async throws {
    let opened = Date().addingTimeInterval(-10)
    let dialog = try #require(ScreenDialog.parse("Go on?\n❯ 1. Yes\n  2. No\n"))
    var session = FixtureDemo.docs(source: "fixture", now: opened).session
    session.state = .needsYou(reason: .question)
    session.statusSource = .heuristic
    session.updatedAt = opened
    session.pendingPermission = dialog.permissionRequest(askedAt: opened)
    session.capabilities.insert(.answerPermission)
    let source = FixtureSource(id: "fixture", sessions: [session])
    let registry = SessionRegistry(refreshInterval: .seconds(60))
    await registry.register(source)
    await registry.start()
    defer { Task { await registry.stop() } }

    await registry.record(HookSignal(agentSessionID: "docs", state: .idle, at: opened.addingTimeInterval(-5)))
    let before = try #require(await registry.session("fixture:docs"))
    #expect(before.pendingPermission?.id == dialog.id)
    #expect(before.state == .needsYou(reason: .question))

    // A newer "needs you" (a held hook that timed out) keeps the dialog: it is the way to answer.
    await registry.record(HookSignal(agentSessionID: "docs", state: .needsYou(reason: .permission), at: Date()))
    #expect(await registry.session("fixture:docs")?.pendingPermission?.id == dialog.id)

    await registry.record(HookSignal(agentSessionID: "docs", state: .working, at: Date().addingTimeInterval(1)))
    let after = try #require(await registry.session("fixture:docs"))
    #expect(after.state == .working)
    #expect(after.pendingPermission == nil)
    #expect(after.statusSource == .hook)
  }
}

@Suite(.timeLimit(.minutes(5)))
struct SubscriptionStreamsTests {
  func entry(_ id: String, _ text: String = "t") -> TranscriptEntry {
    TranscriptEntry(id: id, role: .assistant, text: text)
  }

  @Test func transcriptUpdatesAppendOrReplace() {
    let a = entry("a")
    let b = entry("b")
    #expect(SubscriptionStreams.transcriptUpdate(previous: nil, current: [a])?.replace == true)
    #expect(SubscriptionStreams.transcriptUpdate(previous: [a], current: [a]) == nil)
    let appended = SubscriptionStreams.transcriptUpdate(previous: [a], current: [a, b])
    #expect(appended?.entries == [b])
    #expect(appended?.replace == false)
    let edited = SubscriptionStreams.transcriptUpdate(previous: [a, b], current: [a, entry("b", "longer")])
    #expect(edited?.replace == true)
    #expect(edited?.entries.count == 2)
  }

  @Test func largeTranscriptsAreSplitUnderTheFrameCap() throws {
    let entries = (0 ..< 40).map { entry("e\($0)", String(repeating: "x", count: WireLimits.maxTextCharacters)) }
    let frames = SubscriptionStreams.transcriptFrames("s", entries, replace: true)
    #expect(frames.count > 1)
    var total = 0
    for (index, frame) in frames.enumerated() {
      let size = try #require(ClientConnection.encode(frame)).utf8.count
      #expect(size <= WireLimits.maxFrameBytes)
      guard case let .transcript(_, chunk, replace) = frame else { continue }
      #expect(replace == (index == 0))
      total += chunk.count
    }
    #expect(total == 40)
  }

  @Test func oversizedScreensKeepTheNewestPartUnderTheCap() throws {
    let vt = String(repeating: "\u{1B}[31mred\u{1B}[0m\r\n", count: 30000)
    let snapshot = ScreenSnapshot(sessionId: "s", columns: 80, rows: 24, vt: vt, capturedAt: Date())
    let fitted = SubscriptionStreams.fitted(snapshot)
    #expect(fitted.vt.utf8.count <= WireLimits.maxScreenBytes)
    #expect(try #require(ClientConnection.encode(.screen(fitted))).utf8.count <= WireLimits.maxFrameBytes)
    #expect(vt.hasSuffix(fitted.vt))
  }
}
