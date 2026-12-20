import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Archiving a finished session from a client: it is parked for every device, refused once the session works or needs
/// the user again, audited, and never reaches the terminal. A client has no way to end a terminal.
@Suite(.timeLimit(.minutes(5)))
struct ArchiveSessionTests {
  private func finished(_ id: String, state: SessionState) -> SessionSummary {
    SessionSummary(
      id: id, title: "Finished \(id)", agent: "shell", source: "fixture", cwd: "/tmp/\(id)", state: state,
      statusSource: .heuristic, updatedAt: Date(), capabilities: [.readScreen, .sendText]
    )
  }

  @Test func archiveParksOnlyAFinishedSession() async throws {
    let source = FixtureSource(id: "fixture")
    await source.add(finished("shell-done", state: .done))
    await source.add(finished("shell-busy", state: .working))
    let registry = try SessionRegistry(refreshInterval: .seconds(60), parkingIn: makeTempDirectory())
    await registry.register(source)
    await registry.start()
    defer { Task { await registry.stop() } }
    await #expect(throws: WireError.self, "a session that resumed working is not archived") {
      try await registry.archive(sessionID: "fixture:shell-busy")
    }
    #expect(await registry.session("fixture:shell-busy")?.parking == nil)
    await #expect(throws: SourceError.unknownSession("fixture:nope")) {
      try await registry.archive(sessionID: "fixture:nope")
    }
    try await registry.archive(sessionID: "fixture:shell-done")
    #expect(await registry.session("fixture:shell-done")?.parking?.until == nil)
    #expect(await registry.session("fixture:shell-done") != nil, "the terminal and its session stay")
    #expect(await source.recordedWrites.isEmpty, "archiving never reaches the terminal")
  }

  @Test func aDeviceArchivesOverItsConnectionAndEveryOutcomeIsAudited() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    await host.fixture.add(finished("shell-done", state: .idle))
    await host.fixture.add(finished("shell-busy", state: .working))
    await host.runtime.registry.refresh(sourceID: "fixture")
    let phone = try await host.pairDevice(name: "Phone")
    let client = host.connect(token: phone.token)
    defer { client.close() }
    try await client.hello(deviceId: phone.deviceId)
    _ = try await client.receive()

    try await client.send(.archiveSession(requestId: "busy", sessionId: "fixture:shell-busy"))
    #expect(try await client.receive { $0.writeResult("busy") }?.code == .refused)
    try await client.send(.archiveSession(requestId: "done", sessionId: "fixture:shell-done"))
    #expect(try await client.receive { $0.writeResult("done") } == nil)

    let archives = await host.runtime.audit.outcomes().filter { $0.kind == .parkSession && $0.detail == "archived" }
    #expect(archives.map(\.result) == ["refused", "ok"])
    #expect(await host.runtime.registry.session("fixture:shell-done")?.parking != nil)
    #expect(await host.fixture.recordedWrites.isEmpty, "nothing was typed into or closed in a terminal")
  }
}
