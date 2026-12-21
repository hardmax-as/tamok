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

  @Test func theMarkerNamesTheSessionOfAProcess() async throws {
    let world = try KimiWorld()
    try world.addSession(KimiWorld.other)
    try world.open()
    let enricher = world.enricher()
    let result = await enricher.enrich(processes: [KimiWorld.process(), KimiWorld.process(KimiWorld.pid + 1)])
    let row = try #require(result[KimiWorld.pid])
    #expect(row.agent == .kimi && row.agentSessionID == KimiWorld.session)
    #expect(row.title == "plain hello" && row.model == SessionModel(name: "fixture-model"))
    #expect(row.state == .idle && row.statusSource == .stateFile)
    #expect(row.preview?.hasPrefix("This answer takes its time.") == true && row
      .activityLine == "$ echo \"<a>\" && false")
    #expect(try await enricher.transcript(path: #require(row.transcriptPath), limit: 50).count == 12)

    // The second process in the same folder has no session open: Kimi makes one with the first message.
    let new = try #require(result[KimiWorld.pid + 1])
    #expect(new.agent == .kimi && new.agentSessionID == nil && new.transcriptPath == nil)
    #expect(new.state == .unknown && new.title == "Kimi · shop")
    #expect(new.updatedAt == KimiWorld.started, "a fixed time, so an idle row does not look active")
  }

  @Test func theRowFollowsTheProcessToAnotherSession() async throws {
    let world = try KimiWorld()
    try world.addSession(KimiWorld.other, title: "Second")
    let enricher = world.enricher()
    let first = try world.open()
    #expect(await session(enricher) == KimiWorld.session)
    try FileManager.default.removeItem(at: first)
    #expect(await session(enricher) == nil)
    try world.open(KimiWorld.other)
    #expect(await session(enricher) == KimiWorld.other)
  }

  @Test func markersInTwoSessionsNameNone() async throws {
    let world = try KimiWorld()
    try world.addSession(KimiWorld.other)
    try world.open()
    try world.open(KimiWorld.other)
    #expect(await session(world.enricher()) == nil)
  }

  /// A killed Kimi leaves its marker, and its pid can belong to another process later.
  @Test func aLeftoverMarkerNamesNothing() async throws {
    let world = try KimiWorld()
    let enricher = world.enricher()
    try world.open()
    #expect(await session(enricher) == KimiWorld.session)
    world.replaceProcess(started: KimiWorld.started + 7200)
    #expect(await session(enricher) == nil)
    world.replaceProcess(started: nil)
    #expect(await session(enricher) == nil)
  }

  @Test(arguments: [["pid": 1], ["version": 2], ["startedAt": 1_797_800_000_000]] as [[String: any Sendable]])
  func aMarkerThatDoesNotFitItsProcessNamesNothing(change: [String: any Sendable]) async throws {
    let world = try KimiWorld()
    try world.open(KimiWorld.session, change)
    #expect(await session(world.enricher()) == nil)
  }

  @Test func theChildAnUpdatedKimiRunsAsHasTheSession() async throws {
    let world = try KimiWorld()
    try world.open(pid: KimiWorld.pid + 1)
    var process = KimiWorld.process()
    process.pids = [KimiWorld.pid, KimiWorld.pid + 1]
    #expect(await session(world.enricher(), process) == KimiWorld.session)
  }

  @Test func linkedFilesAreNotFollowed() async throws {
    let world = try KimiWorld()
    try world.open()
    let wire = world.temp.url.appending(path: KimiWorld.folder(KimiWorld.session) + "/agents/main/wire.jsonl")
    let real = world.temp.url.appending(path: "elsewhere.jsonl")
    try FileManager.default.moveItem(at: wire, to: real)
    try FileManager.default.createSymbolicLink(at: wire, withDestinationURL: real)
    let row = await world.enricher().enrich(processes: [KimiWorld.process()])[KimiWorld.pid]
    #expect(row?.agentSessionID == KimiWorld.session && row?.transcriptPath == nil && row?.state == .unknown)

    let fake = try KimiWorld()
    let marker = try fake.open()
    let target = fake.temp.url.appending(path: "marker.json")
    try FileManager.default.moveItem(at: marker, to: target)
    try FileManager.default.createSymbolicLink(at: marker, withDestinationURL: target)
    #expect(await session(fake.enricher()) == nil)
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

  @Test func theTurnDecidesTheState() async throws {
    let world = try KimiWorld()
    let enricher = world.enricher()
    try world.open()
    func state() async -> SessionState? {
      await enricher.enrich(processes: [KimiWorld.process()])[KimiWorld.pid]?.state
    }
    let time = 1_797_875_000_000
    try world.append([["type": "turn.prompt", "turnId": 9, "origin": ["kind": "user"], "time": time]])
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
    try world.append([["type": "turn.ended", "turnId": 9, "reason": "failed", "time": time + 5]])
    #expect(await state() == .failed)
    #expect(await enricher.enrich(processes: [KimiWorld.process()])[KimiWorld.pid]?.updatedAt
      == Date(timeIntervalSince1970: Double(time + 5) / 1000))
  }

  /// What was open before this process opened the session was left by a killed run, or is another Kimi's turn.
  @Test func anotherRunsOpenTurnIsNotThisOnes() async throws {
    let world = try KimiWorld()
    let time = 1_797_875_000_000
    try world.append([
      ["type": "turn.prompt", "turnId": 9, "origin": ["kind": "user"], "time": time],
      ["type": "interaction.request", "id": "a", "kind": "approval", "time": time + 1],
    ])
    try world.open(opened: Date(timeIntervalSince1970: Double(time) / 1000 + 60))
    let enricher = world.enricher()
    #expect(await enricher.enrich(processes: [KimiWorld.process()])[KimiWorld.pid]?.state == .idle)
    try world.append([["type": "turn.prompt", "turnId": 10, "origin": ["kind": "user"], "time": time + 61000]])
    #expect(await enricher.enrich(processes: [KimiWorld.process()])[KimiWorld.pid]?.state == .working)
  }

  @Test func aRecordLargerThanTheTailDoesNotEndTheTurn() async throws {
    let world = try KimiWorld()
    try world.open()
    func record(_ bytes: Int) -> [String: Any] {
      let part = ["type": "image_url", "url": String(repeating: "x", count: bytes)]
      let result: [String: Any] = ["output": [part]]
      return [
        "type": "context.append_loop_event", "time": 1_797_875_000_001,
        "event": ["type": "tool.result", "toolCallId": "big", "result": result],
      ]
    }
    let enricher = world.enricher()
    try world.append([["type": "turn.prompt", "origin": ["kind": "user"], "time": 1_797_875_000_000], record(600_000)])
    #expect(await enricher.enrich(processes: [KimiWorld.process()])[KimiWorld.pid]?.state == .working)
    try world.append([record(5_000_000)])
    #expect(await enricher.enrich(processes: [KimiWorld.process()])[KimiWorld.pid]?.state == .unknown)
  }
}
