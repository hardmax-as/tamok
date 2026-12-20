import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Subagents end to end against a real server and the fixture demo (TAM-47): the parent session carries its
/// subagents, `readSubagent` answers with the transcript and one `writeResult`, is never audited as a write,
/// and refuses subagents the session does not list.
@Suite(.timeLimit(.minutes(1)))
struct SubagentHostTests {
  @Test func snapshotCarriesTheDemoParentsThreeSubagents() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    guard case let .snapshot(_, sessions) = try await client.receive() else {
      Issue.record("expected a snapshot")
      return
    }
    let parent = try #require(sessions.first { $0.id == "fixture:auth" })
    #expect(parent.subagents?.map(\.status) == [.running, .done, .failed])
    #expect(parent.runningSubagentCount == 1)
    #expect(sessions.filter { $0.id != "fixture:auth" }.allSatisfy { $0.subagents == nil })
  }

  @Test func readSubagentAnswersWithTheTranscriptThenOneResult() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (client, _) = try await connected(host)
    defer { client.close() }

    let id = FixtureDemo.subagentIDs[0]
    try await client.send(.readSubagent(requestId: "read-1", sessionId: "fixture:auth", subagentId: id))
    let frames = try await client.receive { $0.contains { $0.writeResult("read-1") != nil } }
    let transcript = frames.compactMap { frame -> SubagentTranscript? in
      guard case let .subagentTranscript(value) = frame else { return nil }
      return value
    }
    #expect(transcript.count == 1)
    #expect(transcript.first?.sessionId == "fixture:auth")
    #expect(transcript.first?.subagentId == id)
    #expect(transcript.first?.entries.first?.role == .user)
    #expect(frames.last?.writeResult("read-1") == .some(nil), "the transcript arrives before the result")
    #expect(await host.runtime.audit.entries().isEmpty, "a read is not audited as a write")
    #expect(await host.fixture.recordedWrites.isEmpty)
  }

  @Test func readSubagentRefusesUnknownSubagentsAndSessions() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (client, _) = try await connected(host)
    defer { client.close() }

    try await client.send(.readSubagent(
      requestId: "read-2",
      sessionId: "fixture:auth",
      subagentId: "a0000000000000000"
    ))
    let unknown = try await client.receive { $0.writeResult("read-2") }
    #expect(unknown?.code == .unknownSession)

    try await client.send(.readSubagent(requestId: "read-3", sessionId: "fixture:nope", subagentId: "a1"))
    #expect(try await client.receive { $0.writeResult("read-3") }?.code == .unknownSession)

    // A subagent id from another session is not readable through this one.
    try await client.send(.readSubagent(
      requestId: "read-4",
      sessionId: "fixture:docs",
      subagentId: FixtureDemo.subagentIDs[0]
    ))
    #expect(try await client.receive { $0.writeResult("read-4") }?.code == .unknownSession)
  }

  @Test func oversizedTranscriptsAreCutToOneFrame() {
    let entries = (0 ..< 400).map { index in
      TranscriptEntry(id: "e\(index)", role: .assistant, text: String(repeating: "x", count: 20000))
    }
    let frame = ClientConnection.subagentFrame(sessionId: "s", subagentId: "a1", entries: entries)
    let size = ClientConnection.encode(frame)?.utf8.count ?? .max
    #expect(size <= WireLimits.maxFrameBytes)
    guard case let .subagentTranscript(value) = frame else {
      Issue.record("expected a subagent transcript")
      return
    }
    #expect(value.entries.last?.id == "e399", "the newest entries are kept")
    #expect(value.entries.allSatisfy { $0.text.count <= WireLimits.maxTextCharacters })
  }

  private func connected(_ host: TestHost) async throws -> (WSClient, PairResponse) {
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    try await client.hello(deviceId: device.deviceId)
    _ = try await client.receive()
    return (client, device)
  }
}
