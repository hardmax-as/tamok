import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Which session a Kimi process gets. A wrong conversation is worse than none.
@Suite(.timeLimit(.minutes(5)))
struct KimiEnricherTests {
  private func session(_ enricher: KimiEnricher, _ process: KimiProcess = KimiWorld.process()) async -> String? {
    await enricher.enrich(processes: [process])[process.pid]?.agentSessionID
  }

  @Test func theLockNamesTheSessionOfAProcess() async throws {
    let world = try KimiWorld()
    try world.addSession(KimiWorld.other)
    try world.lock()
    let enricher = world.enricher()
    let result = await enricher.enrich(processes: [KimiWorld.process(), KimiWorld.process(KimiWorld.pid + 1)])
    let row = try #require(result[KimiWorld.pid])
    #expect(row.agent == .kimi && row.agentSessionID == KimiWorld.session)
    #expect(row.title == "Fix the login redirect")
    #expect(row.state == .idle && row.statusSource == .stateFile)
    #expect(row.preview == "The redirect is missing. **Fixed** in `src/login.ts`.")
    #expect(row.activityLine == "The redirect is missing. Fixed in src/login.ts.")
    #expect(try await enricher.transcript(path: #require(row.transcriptPath), limit: 50).count == 5)

    // The second process in the same folder has no lock. Its session is unknown, not guessed.
    let unknown = try #require(result[KimiWorld.pid + 1])
    #expect(unknown.agent == .kimi && unknown.agentSessionID == nil && unknown.transcriptPath == nil)
    #expect(unknown.state == .unknown && unknown.title == "Kimi · shop")
    #expect(unknown.updatedAt == KimiWorld.started, "a fixed time, so an idle row does not look active")
  }

  @Test func anIdleProcessKeepsTheSessionItWasSeenIn() async throws {
    let world = try KimiWorld()
    let enricher = world.enricher()
    try world.lock()
    #expect(await session(enricher) == KimiWorld.session)
    try world.unlock()
    world.pass(.seconds(2))
    #expect(await session(enricher) == KimiWorld.session)
    // Nobody touched the lock folder since, however long the host slept.
    world.pass(.seconds(3600))
    #expect(await session(enricher) == KimiWorld.session)
  }

  @Test func aNewSessionReplacesTheOldOne() async throws {
    let world = try KimiWorld()
    try world.addSession(KimiWorld.other, title: "Second")
    let enricher = world.enricher()
    try world.lock()
    #expect(await session(enricher) == KimiWorld.session)
    try world.lock(KimiWorld.other)
    world.pass(.seconds(2))
    #expect(await session(enricher) == nil, "two locks: either could be on screen")
    try world.unlock()
    world.pass(.seconds(2))
    #expect(await session(enricher) == KimiWorld.other)
  }

  @Test func aLockThatCouldHaveComeAndGoneUnseenEndsTheMemory() async throws {
    let world = try KimiWorld()
    let enricher = world.enricher()
    try world.lock()
    #expect(await session(enricher) == KimiWorld.session)
    try world.unlock()
    world.pass(.seconds(3))
    #expect(await session(enricher) == nil)
    world.pass(.seconds(1))
    #expect(await session(enricher) == nil, "it does not come back without a lock")
  }

  @Test func aReusedPidOrAnotherOwnerEndsTheMemory() async throws {
    let world = try KimiWorld()
    let enricher = world.enricher()
    try world.lock()
    #expect(await session(enricher) == KimiWorld.session)
    world.replaceProcess(started: KimiWorld.started + 7200)
    #expect(await session(enricher) == nil, "the lock is older than the process with its pid")

    world.replaceProcess(started: KimiWorld.started)
    #expect(await session(enricher) == KimiWorld.session)
    try world.lock(pid: KimiWorld.pid + 1)
    world.pass(.seconds(1))
    #expect(await session(enricher) == nil, "another process works in that session now")
  }

  /// Kimi opens a session another Kimi works in read-only, without a lock. That takes a key press in its terminal.
  @Test func aSessionOpenedReadOnlyEndsTheMemory() async throws {
    let world = try KimiWorld()
    try world.addSession(KimiWorld.other)
    let enricher = world.enricher()
    world.type()
    try world.lock()
    // Longer than Linux may lag behind with the terminal's last input.
    world.pass(.seconds(10))
    #expect(await session(enricher) == KimiWorld.session)
    try world.unlock()
    try world.lock(KimiWorld.other, pid: KimiWorld.pid + 1)
    world.pass(.seconds(1))
    #expect(await session(enricher) == KimiWorld.session, "nobody touched this terminal since")
    world.type()
    #expect(await session(enricher) == nil, "it could show the other session now")

    // Another workspace's session cannot be opened here, and a killed Kimi's lock occupies nothing.
    for (bucket, pid) in [("wd_other_0123456789ab", KimiWorld.pid + 1), ("wd_shop_0123456789ab", KimiWorld.pid + 9)] {
      let world = try KimiWorld()
      try world.addSession(KimiWorld.other, bucket: bucket)
      let enricher = world.enricher()
      try world.lock()
      #expect(await session(enricher) == KimiWorld.session)
      try world.unlock()
      try world.lock(KimiWorld.other, pid: pid)
      world.pass(.seconds(1))
      world.type()
      #expect(await session(enricher) == KimiWorld.session)
    }
  }

  /// Rex scans one pane before a write. That must not hide a change in another pane.
  @Test func aScanOfOneProcessKeepsTheOthersUpToDate() async throws {
    let world = try KimiWorld()
    try world.addSession(KimiWorld.other)
    let enricher = world.enricher()
    try world.lock()
    #expect(await session(enricher) == KimiWorld.session)
    try world.unlock()
    try world.lock(KimiWorld.other)
    world.pass(.seconds(2))
    _ = await enricher.enrich(processes: [KimiWorld.process(KimiWorld.pid + 2)])
    try world.unlock(KimiWorld.other)
    world.pass(.seconds(2))
    #expect(await session(enricher) == KimiWorld.other)
  }

  @Test(arguments: [
    ["clientDisplayName": "Kimi Code Web"], ["clientIdentity": "kimi_code_desktop"], ["token": "1:other"],
    ["hostname": "another-mac"], ["version": 2],
  ] as [[String: any Sendable]])
  func aLockThatIsNotTheTerminalsNamesNothing(change: [String: any Sendable]) async throws {
    let world = try KimiWorld()
    try world.lock(KimiWorld.session, pid: KimiWorld.pid, change)
    var process = KimiWorld.process()
    process.cwd = "/work/elsewhere"
    #expect(await session(world.enricher(), process) == nil)
  }

  /// macOS renames itself between networks, so an old host name counts when the folder agrees.
  @Test func aRenamedMacStillMatchesInTheSameFolder() async throws {
    let world = try KimiWorld()
    try world.lock(KimiWorld.session, pid: KimiWorld.pid, ["hostname": "old-name.local"])
    #expect(await session(world.enricher()) == KimiWorld.session)
  }

  @Test func theSessionReportedToRostaNamesAnIdleProcess() async throws {
    let world = try KimiWorld()
    try world.addSession(KimiWorld.other)
    let enricher = world.enricher()
    let reported = KimiWorld.process(reported: KimiWorld.session)
    #expect(await session(enricher, reported) == KimiWorld.session)
    try world.lock(KimiWorld.other)
    #expect(await session(enricher, reported) == nil, "the report and the lock disagree")
  }

  @Test func theChildAnUpdatedKimiRunsAsOwnsTheSession() async throws {
    let world = try KimiWorld()
    try world.lock(pid: KimiWorld.pid + 1)
    var process = KimiWorld.process()
    process.pids = [KimiWorld.pid, KimiWorld.pid + 1]
    #expect(await session(world.enricher(), process) == KimiWorld.session)
  }

  @Test func ambiguousLinkedOrUnreadableFilesGiveNoChat() async throws {
    // The same id in two workspaces.
    let twice = try KimiWorld()
    try twice.addSession(KimiWorld.session, bucket: "wd_copy_0123456789ab")
    try twice.lock()
    #expect(await session(twice.enricher()) == nil)

    // A record that is a symlink.
    let linked = try KimiWorld()
    try linked.lock()
    let wire = linked.temp.url.appending(path: KimiWorld.wire(KimiWorld.session))
    let real = linked.temp.url.appending(path: "elsewhere.jsonl")
    try FileManager.default.moveItem(at: wire, to: real)
    try FileManager.default.createSymbolicLink(at: wire, withDestinationURL: real)
    let row = await linked.enricher().enrich(processes: [KimiWorld.process()])[KimiWorld.pid]
    #expect(row?.agentSessionID == KimiWorld.session && row?.transcriptPath == nil && row?.state == .unknown)

    // A lock that is a symlink proves nothing about any session.
    let fake = try KimiWorld()
    let target = try fake.temp.write("lock.json", Fixture.data("synthetic/kimi/session.lock"))
    try FileManager.default.createSymbolicLink(
      at: fake.locks.appending(path: KimiWorld.session + ".lock"), withDestinationURL: target
    )
    #expect(await session(fake.enricher()) == nil)
    // It does not hide the real ones either.
    try fake.addSession(KimiWorld.other)
    try fake.lock(KimiWorld.other)
    #expect(await session(fake.enricher()) == KimiWorld.other)
  }

  @Test func aRecordFromANewerKimiIsNotGuessedAt() {
    #expect(KimiWire.isReadable(header: Data(#"{"type":"metadata","protocol_version":"1.9","created_at":1}"#.utf8)))
    for header in [
      #"{"type":"metadata","protocol_version":"1.9","min_protocol_version":"1.6"}"#,
      #"{"type":"metadata","protocol_version":"2.0"}"#, #"{"type":"turn.prompt"}"#, "not json",
    ] {
      #expect(!KimiWire.isReadable(header: Data(header.utf8)), "\(header)")
    }
  }

  @Test func theTurnDecidesTheStateWhileTheLockIsHeld() async throws {
    let world = try KimiWorld()
    let enricher = world.enricher()
    try world.lock()
    func state() async -> SessionState? {
      await enricher.enrich(processes: [KimiWorld.process()])[KimiWorld.pid]?.state
    }
    let time = 1_797_840_100_000
    try world.append([["type": "turn.prompt", "turnId": 1, "origin": ["kind": "user"], "time": time]])
    #expect(await state() == .working)
    try world.append([["type": "interaction.request", "id": "a", "kind": "approval", "time": time + 1]])
    #expect(await state() == .needsYou(reason: .permission))
    try world.append([
      ["type": "interaction.resolved", "id": "a", "time": time + 2],
      ["type": "interaction.request", "id": "q", "kind": "question", "time": time + 3],
    ])
    #expect(await state() == .needsYou(reason: .question))
    try world.append([["type": "interaction.resolved", "id": "q", "time": time + 4]])
    #expect(await state() == .working)
    try world.append([["type": "turn.ended", "turnId": 1, "reason": "failed", "time": time + 5]])
    #expect(await state() == .failed)
    try world.append([["type": "turn.prompt", "turnId": 2, "origin": ["kind": "user"], "time": time + 6]])
    #expect(await state() == .working)
    // Kimi keeps the lock as long as it works: without it, the open turn is a crash's leftover.
    try world.unlock()
    world.pass(.seconds(1))
    #expect(await state() == .idle)
    #expect(await enricher.enrich(processes: [KimiWorld.process()])[KimiWorld.pid]?.updatedAt
      == Date(timeIntervalSince1970: Double(time + 6) / 1000))
  }

  /// Resuming a session that was killed mid-turn takes its lock, but nothing in it is open any more.
  @Test func aCrashedTurnIsNotReportedWhenTheSessionIsOpenedAgain() async throws {
    let world = try KimiWorld()
    let time = 1_797_840_100_000
    try world.append([
      ["type": "turn.prompt", "turnId": 1, "origin": ["kind": "user"], "time": time],
      ["type": "interaction.request", "id": "a", "kind": "approval", "time": time + 1],
    ])
    try world.lock(KimiWorld.session, pid: KimiWorld.pid, ["startedAt": time + 60000])
    let enricher = world.enricher()
    #expect(await enricher.enrich(processes: [KimiWorld.process()])[KimiWorld.pid]?.state == .idle)
    try world.append([["type": "turn.prompt", "turnId": 2, "origin": ["kind": "user"], "time": time + 61000]])
    #expect(await enricher.enrich(processes: [KimiWorld.process()])[KimiWorld.pid]?.state == .working)
  }

  @Test func aRecordLargerThanTheTailDoesNotEndTheTurn() async throws {
    let world = try KimiWorld()
    try world.lock()
    func record(_ bytes: Int) -> [String: Any] {
      let part = ["type": "image_url", "url": String(repeating: "x", count: bytes)]
      let result: [String: Any] = ["output": [part]]
      return [
        "type": "context.append_loop_event", "time": 1_797_840_100_001,
        "event": ["type": "tool.result", "toolCallId": "big", "result": result],
      ]
    }
    let enricher = world.enricher()
    try world.append([["type": "turn.prompt", "origin": ["kind": "user"], "time": 1_797_840_100_000], record(600_000)])
    #expect(await enricher.enrich(processes: [KimiWorld.process()])[KimiWorld.pid]?.state == .working)
    try world.append([record(5_000_000)])
    #expect(await enricher.enrich(processes: [KimiWorld.process()])[KimiWorld.pid]?.state == .unknown)
  }

  /// The locks are sampled on their own while a Kimi runs, however seldom rows are built.
  @Test func locksAreSampledBetweenRows() async throws {
    let world = try KimiWorld()
    try world.addSession(KimiWorld.other)
    let enricher = KimiEnricher(system: .init(
      store: { [path = world.temp.url.path] in KimiStore(path) }, startedAt: { _ in KimiWorld.started },
      lastInput: { _ in nil }, sampleInterval: .milliseconds(20)
    ))
    #expect(await session(enricher) == nil)
    try world.lock(KimiWorld.other)
    try await Task.sleep(for: .milliseconds(300))
    try world.unlock(KimiWorld.other)
    try await Task.sleep(for: .milliseconds(100))
    #expect(await session(enricher) == KimiWorld.other)
  }
}
