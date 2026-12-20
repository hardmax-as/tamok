import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Parked and snoozed sessions (TAM-138): host state, synced to every paired device, cleared when the agent needs the
/// user. Parking never reaches the agent.
@Suite(.timeLimit(.minutes(5)))
struct ParkingTests {
  private struct World {
    let registry: SessionRegistry
    let source: FixtureSource
    let directory: URL
  }

  private func makeRegistry(directory: URL? = nil, clock: TestClock = TestClock()) async throws -> World {
    let directory = try directory ?? makeTempDirectory()
    let source = FixtureSource(id: "fixture")
    await source.seedDemo()
    try await source.setState(.idle, preview: nil, sessionID: "docs")
    let registry = SessionRegistry(
      refreshInterval: .seconds(60), parkingIn: directory, now: { clock.now }
    )
    await registry.register(source)
    await registry.start()
    return World(registry: registry, source: source, directory: directory)
  }

  @Test func parkHidesUntilUnparkedAndReachesEverySubscriber() async throws {
    let world = try await makeRegistry()
    let registry = world.registry
    let source = world.source
    defer { Task { await registry.stop() } }
    #expect(await registry.session("fixture:docs")?.capabilities.contains(.park) == true)
    let watcher = await registry.connect(lastSeq: nil)
    defer { Task { await registry.disconnect(watcher.id) } }

    try await registry.park(sessionID: "fixture:docs", until: nil)
    let parking = try #require(await registry.session("fixture:docs")?.parking)
    #expect(parking.until == nil)
    var updates = watcher.stream.makeAsyncIterator()
    let update = try #require(await updates.next())
    #expect(update.updatedSession?.id == "fixture:docs")
    #expect(update.updatedSession?.parking == parking)

    await registry.unpark(sessionID: "fixture:docs")
    #expect(await registry.session("fixture:docs")?.parking == nil)
    #expect(await source.recordedWrites.isEmpty, "parking never reaches the agent")
  }

  @Test func theAgentNeedingTheUserClearsParkingAtOnce() async throws {
    let world = try await makeRegistry()
    let registry = world.registry
    let source = world.source
    let directory = world.directory
    defer { Task { await registry.stop() } }
    try await registry.park(sessionID: "fixture:docs", until: nil)

    for reason in [SessionState.NeedsYouReason.permission, .question, .input] {
      try await source.setState(.idle, preview: nil, sessionID: "docs")
      await registry.refresh(sourceID: "fixture")
      try await registry.park(sessionID: "fixture:docs", until: nil)
      try await source.setState(.needsYou(reason: reason), preview: nil, sessionID: "docs")
      await registry.refresh(sourceID: "fixture")
      #expect(await registry.session("fixture:docs")?.parking == nil)
      #expect(ParkingFile(directory: directory).load()["fixture:docs"] == nil)
    }
    await #expect(throws: WireError.self) {
      try await registry.park(sessionID: "fixture:docs", until: nil)
    }
  }

  @Test func aFailureAfterParkingBringsTheSessionBackButTheFailureItWasParkedWithDoesNot() async throws {
    let world = try await makeRegistry()
    let registry = world.registry
    let source = world.source
    defer { Task { await registry.stop() } }
    try await registry.park(sessionID: "fixture:docs", until: nil)
    try await source.setState(.failed, preview: nil, sessionID: "docs")
    await registry.refresh(sourceID: "fixture")
    #expect(await registry.session("fixture:docs")?.parking == nil)

    try await registry.park(sessionID: "fixture:docs", until: nil)
    await registry.refresh(sourceID: "fixture")
    #expect(await registry.session("fixture:docs")?.parking != nil, "parked while failed stays parked")
    try await source.setState(.working, preview: nil, sessionID: "docs")
    await registry.refresh(sourceID: "fixture")
    #expect(await registry.session("fixture:docs")?.parking != nil)
    try await source.setState(.failed, preview: nil, sessionID: "docs")
    await registry.refresh(sourceID: "fixture")
    #expect(await registry.session("fixture:docs")?.parking == nil, "a later failure brings it back")
  }

  @Test func aSnoozeEndsAtItsTime() async throws {
    let clock = TestClock()
    let world = try await makeRegistry(clock: clock)
    let registry = world.registry
    defer { Task { await registry.stop() } }
    let until = clock.now.addingTimeInterval(3 * 3600)
    try await registry.park(sessionID: "fixture:docs", until: until)
    #expect(await registry.session("fixture:docs")?.parking?.until == until)
    clock.advance(3 * 3600 - 1)
    await registry.refresh(sourceID: "fixture")
    #expect(await registry.session("fixture:docs")?.parking != nil)
    clock.advance(1)
    await registry.refresh(sourceID: "fixture")
    #expect(await registry.session("fixture:docs")?.parking == nil)
  }

  @Test func parkingSurvivesARestartAndRefusesBadRequests() async throws {
    let clock = TestClock()
    let world = try await makeRegistry(clock: clock)
    let registry = world.registry
    let directory = world.directory
    try await registry.park(sessionID: "fixture:docs", until: clock.now.addingTimeInterval(60))
    await #expect(throws: SourceError.unknownSession("fixture:nope")) {
      try await registry.park(sessionID: "fixture:nope", until: nil)
    }
    for until in [clock.now, clock.now.addingTimeInterval(31 * 24 * 3600)] {
      await #expect(throws: WireError.self) {
        try await registry.park(sessionID: "fixture:auth", until: until)
      }
    }
    await registry.stop()
    #expect(SecureFile.permissions(of: directory.appending(path: "parking.json")) == 0o600)

    let restarted = try await makeRegistry(directory: directory, clock: clock).registry
    defer { Task { await restarted.stop() } }
    #expect(await restarted.session("fixture:docs")?.parking?.until == clock.now.addingTimeInterval(60))
    #expect(await restarted.session("fixture:auth")?.parking == nil)
  }

  @Test func aDeviceParksOverItsConnectionAndAnotherDeviceSeesIt() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    try await host.fixture.setState(.done, preview: nil, sessionID: "docs")
    let phone = try await host.pairDevice(name: "Phone")
    let mac = try await host.pairDevice(name: "Mac")
    let phoneClient = host.connect(token: phone.token)
    let macClient = host.connect(token: mac.token)
    defer {
      phoneClient.close()
      macClient.close()
    }
    try await phoneClient.hello(deviceId: phone.deviceId)
    try await macClient.hello(deviceId: mac.deviceId)
    _ = try await phoneClient.receive()
    _ = try await macClient.receive()

    let until = Date().addingTimeInterval(3600).rounded()
    try await phoneClient.send(.parkSession(requestId: "snooze", sessionId: "fixture:docs", until: until))
    let result = try await phoneClient.receive { $0.writeResult("snooze") }
    #expect(result == nil)
    let seen = try await macClient.receive { frame in
      frame.updatedSession.flatMap { $0.id == "fixture:docs" ? $0.parking : nil }
    }
    #expect(seen.until == until)

    try await macClient.send(.unparkSession(requestId: "unpark", sessionId: "fixture:docs"))
    #expect(try await macClient.receive { $0.writeResult("unpark") } == nil)
    _ = try await phoneClient.receive { frame in
      frame.updatedSession.flatMap { $0.id == "fixture:docs" && $0.parking == nil ? true : nil }
    }
    let audit = await host.runtime.audit.outcomes().filter { $0.sessionId == "fixture:docs" }
    #expect(audit.map(\.kind) == [.parkSession, .unparkSession])
    #expect(audit.first?.detail?.hasPrefix("snoozed until ") == true)
    #expect(audit.allSatisfy { $0.byteCount == 0 && $0.result == "ok" })
    #expect(await host.fixture.recordedWrites.isEmpty, "parking never reaches the agent")
  }
}

private extension Date {
  /// Whole seconds, as the wire's ISO 8601 dates carry them.
  func rounded() -> Date {
    Date(timeIntervalSince1970: timeIntervalSince1970.rounded(.down))
  }
}
