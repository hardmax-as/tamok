import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct PullRequestReadTests {
  @Test func largePRBodiesNeverEnterSessionFrames() throws {
    var session = try CIAlertTests.session("failing")
    session.inboxRow?.pullRequest?.metadata = PullRequestMetadata(body: String(repeating: "x", count: 20 * 1024))
    let sessions = (0 ..< 40).map { index in
      var copy = session
      copy.id = "fixture:\(index)"
      return copy
    }
    let encoded = try #require(ClientConnection.encode(.snapshot(seq: 1, sessions: sessions)))
    #expect(encoded.utf8.count < WireLimits.maxFrameBytes)
    let frame = try WireCoding.decoder().decode(ServerFrame.self, from: Data(encoded.utf8))
    guard case let .snapshot(_, decoded) = frame else { Issue.record("Expected a snapshot"); return }
    #expect(decoded.allSatisfy { $0.inboxRow?.pullRequest?.metadata == nil })
    #expect(decoded.allSatisfy { $0.inboxRow?.pullRequest?.checkRuns == nil })
    #expect(decoded.first?.inboxRow?.pullRequest?.failingCount == 1)
  }
}

extension PullRequestReadTests {
  @Test func readsCachedMetadataWithoutMoreCommandsOrAgentWrites() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let body = try #require(String(data: Fixture.data("synthetic/gh/ci-metadata.json"), encoding: .utf8))
    let runner = PullRequestProviderTests.ghRunner(body)
    let provider = PullRequestProvider(runner: runner, lookups: .fixtures(), ghPath: "/fake/gh", ttl: 3600)
    for session in try await host.fixture.discover() {
      if let cwd = session.cwd {
        await provider.refreshNow(cwd: cwd, branch: session.branch)
      }
    }
    await host.runtime.registry.use(pullRequests: provider)
    await host.runtime.registry.refreshAfterWrite(sourceID: "fixture")
    await provider.waitForRefreshes()
    let count = runner.requests.count
    let device = try await host.pairDevice()
    let client = host.connect(token: device.token)
    defer { client.close() }
    try await client.hello(deviceId: device.deviceId)
    let snapshot = try await client.receive()
    if case let .snapshot(_, sessions) = snapshot {
      #expect(sessions.allSatisfy { $0.inboxRow?.pullRequest?.metadata == nil })
      #expect(sessions.first { $0.id == "fixture:auth" }?.inboxRow?.pullRequest?.detailsAvailable == true)
    } else {
      Issue.record("Expected a snapshot")
    }
    for index in 0 ..< 3 {
      let id = "pr-\(index)"
      try await client.send(.readPullRequest(requestId: id, sessionId: "fixture:auth"))
      let badge: PullRequestBadge = try await client.receive { frame in
        guard case let .pullRequestDetails(request, session, badge) = frame,
              request == id, session == "fixture:auth" else { return nil }
        return badge
      }
      #expect(badge.metadata?.author == "octocat")
      #expect(badge.metadata?.reviewDecision == .changesRequested)
      #expect(badge.metadata?.body?.contains("**checkout**") == true)
      #expect(badge.checkRuns?.first?.durationSeconds == 120)
      let error = try await client.receive { $0.writeResult(id) }
      #expect(error == nil)
    }
    try await client.send(.readPullRequest(requestId: "missing", sessionId: "fixture:missing"))
    let error = try await client.receive { $0.writeResult("missing") }
    #expect(error?.code == .unknownSession)
    #expect(runner.requests.count == count, "Opening a sheet must not refresh gh")
    #expect(await host.fixture.recordedWrites.isEmpty)
    #expect(await host.runtime.audit.entries().isEmpty)
  }
}
