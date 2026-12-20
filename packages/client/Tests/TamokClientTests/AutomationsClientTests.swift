import Foundation
import Synchronization
@testable import TamokClient
import TamokProtocol
import Testing

/// Unit tests for `AutomationsClient` HTTP endpoints, auth headers, error mapping, and in-memory client (`TAM-249`).
@Suite(.serialized, .timeLimit(.minutes(5)))
struct AutomationsClientTests {
  private final nonisolated class StubURLProtocol: URLProtocol {
    static let handler = Mutex<(@Sendable (URLRequest) -> (Int, Data))?>(nil)
    static let requests = Mutex<[URLRequest]>([])

    override static func canInit(with _: URLRequest) -> Bool {
      true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
      request
    }

    override func startLoading() {
      Self.requests.withLock { $0.append(request) }
      let responder = Self.handler.withLock { $0 }
      let (status, body) = responder?(request) ?? (500, Data())
      guard let url = request.url ?? URL(string: "http://127.0.0.1:47800"),
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)
      else {
        client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
        return
      }
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: body)
      client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
  }

  private func makeClient() throws -> AutomationsClient {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubURLProtocol.self]
    let session = PrivateURLSession.make(configuration: config)
    let endpoint = try HostEndpoint(userInput: "http://127.0.0.1:47800")
    return AutomationsClient(endpoint: endpoint, token: "secret-token", session: session)
  }

  private func sampleRule(id: String = "r1") -> AutomationRule {
    AutomationRule(
      id: id, name: "Morning Digest", repoPath: "/Users/example/dev/tamok",
      template: .dailyDigest, trigger: .dailyAt(hour: 8, minute: 30)
    )
  }

  @Test func listSaveToggleRunNowAndDeleteSendAuthenticatedRequests() async throws {
    StubURLProtocol.requests.withLock { $0.removeAll() }
    let rule = sampleRule()
    let snapshot = AutomationsSnapshot(rules: [rule], weeklyPercentUsed: 45)
    let run = AutomationRunRecord(
      id: "run-1", ruleId: rule.id, startedAt: Date(timeIntervalSince1970: 1_800_000_000),
      outcome: .started, sessionId: "zmx:s1", worktreeBranch: "auto/morning-digest-20261209", summary: "ok"
    )
    let encoder = WireCoding.wireEncoder()
    StubURLProtocol.handler.withLock {
      $0 = { request in
        let path = request.url?.path() ?? ""
        switch (request.httpMethod, path) {
        case ("GET", "/v1/automations"):
          return (200, (try? encoder.encode(snapshot)) ?? Data())
        case ("POST", "/v1/automations"):
          return (200, (try? encoder.encode(AutomationRuleUpsertResponse(rule: rule, snapshot: snapshot))) ?? Data())
        case ("POST", "/v1/automations/r1/toggle"):
          return (200, (try? encoder.encode(AutomationRuleUpsertResponse(rule: rule, snapshot: snapshot))) ?? Data())
        case ("POST", "/v1/automations/r1/run"):
          return (200, (try? encoder.encode(AutomationRunResponse(record: run, snapshot: snapshot))) ?? Data())
        case ("DELETE", "/v1/automations/r1"):
          return (
            200,
            (try? encoder.encode(AutomationDeleteResponse(deletedId: "r1", snapshot: AutomationsSnapshot()))) ?? Data()
          )
        default:
          return (404, Data())
        }
      }
    }

    let client = try makeClient()
    let listed = try await client.list()
    #expect(listed.rules == [rule])
    let saved = try await client.save(rule)
    #expect(saved.rule == rule)
    let toggled = try await client.toggle(id: "r1", enabled: false)
    #expect(toggled.rule == rule)
    let ran = try await client.runNow(id: "r1")
    #expect(ran.record.outcome == .started)
    let deleted = try await client.delete(id: "r1")
    #expect(deleted.deletedId == "r1")

    let recorded = StubURLProtocol.requests.withLock { $0 }
    #expect(recorded.count == 5)
    #expect(recorded.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer secret-token" })
  }

  @Test func mapsHTTPErrorsAndRejectsInvalidRuleClientSide() async throws {
    let client = try makeClient()

    let badRule = AutomationRule(
      id: "bad", name: "Too high", repoPath: "/Users/example/repo",
      template: .dailyDigest, trigger: .intervalMinutes(15), weeklyQuotaPausePercent: 99
    )
    await #expect(throws: AutomationsClientError
      .validationFailed(AutomationValidationError.invalidQuotaCeiling.message))
    {
      _ = try await client.save(badRule)
    }

    StubURLProtocol.handler.withLock { $0 = { _ in (401, Data()) } }
    await #expect(throws: AutomationsClientError.unauthorized) { _ = try await client.list() }

    StubURLProtocol.handler.withLock { $0 = { _ in (403, Data()) } }
    await #expect(throws: AutomationsClientError.forbidden) { _ = try await client.list() }

    StubURLProtocol.handler.withLock { $0 = { _ in (404, Data()) } }
    await #expect(throws: AutomationsClientError.notFound) { _ = try await client.delete(id: "missing") }

    StubURLProtocol.handler.withLock { $0 = { _ in (422, Data(#"{"message":"Rule limit reached"}"#.utf8)) } }
    await #expect(throws: AutomationsClientError.validationFailed("Rule limit reached")) {
      _ = try await client.save(sampleRule())
    }
  }

  @Test func inMemoryClientEnforcesQuotaGuardOnRunNow() async throws {
    let rule = sampleRule(id: "mem-1")
    let client = InMemoryAutomationsClient(snapshot: AutomationsSnapshot(
      rules: [rule], quotaGuardPaused: true, weeklyPercentUsed: 85
    ))
    let paused = try await client.runNow(id: "mem-1")
    #expect(paused.record.outcome == .pausedQuotaGuard)
    #expect(paused.record.sessionId == nil)
    #expect(paused.record.worktreeBranch == nil)
  }
}
