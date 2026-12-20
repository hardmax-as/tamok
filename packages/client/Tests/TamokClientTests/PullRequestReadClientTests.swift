import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct PullRequestReadClientTests {
  @Test func demoReadsFullDetailsWhileRowsStayCompact() async throws {
    let (store, connection) = await HostSettingsClientTests().live()
    defer { Task { await connection.stop() } }
    #expect(await eventually { store.sessions["demo-ci"] != nil })
    let row = try #require(store.sessions["demo-ci"]?.inboxRow?.pullRequest)
    #expect(row.metadata == nil && row.checkRuns == nil)
    let details = try #require(try await connection.readPullRequest(sessionId: "demo-ci"))
    #expect(details.metadata?.author == "octocat")
    #expect(details.metadata?.body?.contains("End of the description.") == true)
    #expect(details.checkRuns?.count == 2)
    #expect(store.sessions["demo-ci"]?.inboxRow?.pullRequest?.metadata == nil)
  }

  @Test func oldHostsGetNoUnknownReadAndUnsupportedRepliesFallBack() async throws {
    for advertised in [false, true] {
      var badge = PullRequestBadge(number: 22, state: .open, checks: .passing)
      badge.detailsAvailable = advertised ? true : nil
      let expected = badge
      let session = Fixtures.session("same-id", .idle).withInboxRow(InboxRow(pullRequest: expected))
      let factory = FakeHostFactory { _ in
        (nil, { frame in
          switch frame {
          case .hello: [.snapshot(seq: 1, sessions: [session])]
          case let .ping(nonce): [.pong(nonce: nonce)]
          case let .readPullRequest(id, _):
            [.writeResult(requestId: id, error: WireError(code: .notSupported, message: "Older host"))]
          default: []
          }
        })
      }
      let store = HostStore()
      let connection = HostConnection(
        store: store, deviceId: "test", configuration: Fixtures.fast, makeTransport: { factory.make() }
      )
      await connection.start()
      #expect(await eventually { store.sessions["same-id"] != nil })
      #expect(try await connection.readPullRequest(sessionId: "same-id") == expected)
      let sent = await factory.all.first?.sent ?? []
      let reads = sent.filter {
        if case .readPullRequest = $0 {
          true
        } else {
          false
        }
      }
      #expect(reads.count == (advertised ? 1 : 0))
      await connection.stop()
    }
  }
}
