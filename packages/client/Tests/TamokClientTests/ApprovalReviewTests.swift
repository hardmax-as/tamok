import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct ApprovalReviewTests {
  @Test(arguments: [false, true]) func pagedCommandRequiresAllBytesAndTheMatchingHash(corrupt: Bool) async throws {
    let bytes = Data((String(repeating: "x", count: ApprovalEvidence.pageBytes - 1) + "🐈last hunk").utf8)
    let manifest = ApprovalEvidence(bytes)
    var row = Fixtures.session("agent", .needsYou(reason: .permission))
    var request = PermissionRequest(
      id: "hook-1",
      kind: .toolUse,
      tool: "Edit",
      summary: "Edit file",
      detail: "preview",
      evidenceComplete: false,
      askedAt: Date(timeIntervalSince1970: 1)
    )
    request.pages = manifest
    row.pendingPermission = request
    let session = row
    let factory = FakeHostFactory { _ in
      (nil, { frame in
        switch frame {
        case .hello: return [.snapshot(seq: 1, sessions: [session])]
        case let .ping(nonce): return [.pong(nonce: nonce)]
        case let .readApprovalPage(id, _, _, _, offset):
          var page = bytes.subdata(in: offset ..< min(offset + ApprovalEvidence.pageBytes, bytes.count))
          if corrupt, offset > 0 {
            page[0] = 0
          }
          return [.approvalPage(requestId: id, bytes: page), .writeResult(requestId: id, error: nil)]
        default: return []
        }
      })
    }
    let store = HostStore()
    let connection = HostConnection(store: store, deviceId: "test", configuration: Fixtures.fast) { factory.make() }
    await connection.start()
    #expect(await eventually { store.sessions[session.id] != nil })
    let client = ConnectionHostClient(connection: connection)
    if corrupt {
      await #expect(throws: ConnectionError.self) {
        try await client.readApprovalEvidence(request, sessionId: session.id)
      }
    } else {
      let review = try await client.readApprovalEvidence(request, sessionId: session.id)
      #expect(review.blocks.joined() == String(data: bytes, encoding: .utf8))
      #expect(review.permissionID == manifest.reviewedID(request.id))
    }
    await connection.stop()
  }
}
