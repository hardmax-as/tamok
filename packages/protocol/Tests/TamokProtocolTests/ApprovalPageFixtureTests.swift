import Foundation
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct ApprovalPageFixtureTests {
  @Test func requestAndReply() throws {
    try GoldenFixture.assert(
      ClientFrame.readApprovalPage(
        requestId: "r",
        sessionId: "s",
        permissionId: "p",
        digest: "hash",
        offset: 32768
      ),
      file: "read-approval-page.v1.json"
    )
    try GoldenFixture.assert(
      ServerFrame.approvalPage(requestId: "r", bytes: Data("patch".utf8)),
      file: "approval-page.v1.json"
    )
  }
}
