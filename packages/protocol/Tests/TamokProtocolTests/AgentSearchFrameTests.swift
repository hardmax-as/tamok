import Foundation
@testable import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct AgentSearchFrameTests {
  @Test func v1RequestsAndReply() throws {
    var hello = Hello(deviceId: "phone", lastSeq: nil)
    hello.agentSearchVersion = 1
    try GoldenFixture.assert([
      ClientFrame.hello(hello), .searchAgentSessions(requestId: "q", query: "lantern", scope: .worktree("/tree")),
      .deleteAgentSearchIndex(requestId: "d"),
    ], file: "client-agent-search.v1.json")
    let id = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
    let hit = AgentSearchHit(
      title: "Notes",
      snippet: "a lantern",
      agent: .codex,
      folder: "/tree",
      worktree: "/tree",
      project: "/repo",
      messageCount: 3,
      lastActivity: Date(timeIntervalSince1970: 0),
      sessionId: id
    )
    try GoldenFixture.assert(ServerFrame.agentSearch(requestId: "q", page: AgentSearchPage(
      enabled: true, indexLocation: "/host/AgentSessionSearch/index.sqlite", results: [hit]
    )), file: "server-agent-search.v1.json")
  }
}
