import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct StartHostTests {
  @Test(arguments: [(StartAgent.codex, false), (.codex, true), (.opencode, false)])
  func aPairedClientStartsAndSeesTheNewSessionAndFirstPrompt(agent: StartAgent, configured: Bool) async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let host = try await fixtureHost(directory)
    defer { Task { await host.stop() } }
    let paired = try await host.pairDevice()
    let client = host.connect(token: paired.token)
    defer { client.close() }
    try await client.hello(deviceId: paired.deviceId)
    try await client.send(.readStartOptions(requestId: "options", repoId: directory.path, path: directory.path))
    let options = try await client.receive { frame -> StartOptions? in
      if case let .startOptions(value) = frame {
        return value
      }; return nil
    }
    #expect(options.supportsOpenCode == true)
    let target = try #require(options.targets.first)
    let request = StartSessionRequest(
      sourceId: target.sourceId, targetId: target.id, place: StartPlace(repoId: directory.path, path: directory.path),
      agent: agent, brief: "--flag 'quoted'\nfrom the phone"
    )
    let settings = StartSettings(model: "gpt-6-sol", effort: "high")
    #expect(settings.supported(for: .codex, by: options.launchModels?["codex"] ?? []))
    let frame: ClientFrame = configured ? .startConfiguredSession(
      requestId: "start",
      request: request,
      settings: settings
    )
      : .startSession(requestId: "start", request: request)
    try await client.send(frame)
    let result = try await startReply(client)
    #expect(result.error == nil)
    let session = try #require(result.sessionId)
    try await client.send(.subscribe(sessionId: session, transcript: true, screen: false))
    let transcript = try await client.receive { frame -> [TranscriptEntry]? in
      if case let .transcript(id, entries, _) = frame, id == session {
        return entries
      }; return nil
    }
    #expect(transcript.first?.text == request.brief)
    try await client.send(frame)
    let replay = try await startReply(client)
    #expect(replay == result)
    let summary = try #require(await host.runtime.registry.session(session))
    #expect(summary.agent == agent.rawValue)
    #expect(summary.model?.name == (configured ? settings.model : nil))
    #expect(summary.model?.effort == (configured ? settings.effort : nil))
  }

  /// Review 16: a start with a permission mode arrives in its own frame and starts like a configured one.
  @Test func aPermissionStartArrivesInItsOwnFrame() async throws {
    let directory = try makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let host = try await fixtureHost(directory)
    defer { Task { await host.stop() } }
    let paired = try await host.pairDevice()
    let client = host.connect(token: paired.token)
    defer { client.close() }
    try await client.hello(deviceId: paired.deviceId)
    try await client.send(.readStartOptions(requestId: "options", repoId: directory.path, path: directory.path))
    let options = try await client.receive { frame -> StartOptions? in
      if case let .startOptions(value) = frame {
        return value
      }; return nil
    }
    let target = try #require(options.targets.first)
    let request = StartSessionRequest(
      sourceId: target.sourceId, targetId: target.id, place: StartPlace(repoId: directory.path, path: directory.path),
      agent: .codex, brief: "Look around"
    )
    try await client.send(.startPermissionSession(
      requestId: "read-only", request: request, settings: StartSettings(permission: .readOnly)
    ))
    let result = try await startReply(client)
    #expect(result.error == nil && result.sessionId != nil)
  }

  private func startReply(_ client: WSClient) async throws -> StartSessionResult {
    try await client.receive { frame in
      guard case let .startResult(result) = frame else { return nil }
      return result
    }
  }

  private func fixtureHost(_ directory: URL) async throws -> TestHost {
    let repos = RepoCatalogSource { date in RepoCatalogReading(catalog: RepoCatalog(
      repos: [RepoEntry(id: directory.path, name: "Start test", kind: .folder)], asOf: date
    )) }
    let host = try await TestHost.start(fixtureCode: "STARTTEST", repos: repos)
    await repos.poll()
    return host
  }
}
