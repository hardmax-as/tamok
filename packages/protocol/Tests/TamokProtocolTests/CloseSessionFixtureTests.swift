import Foundation
@testable import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct CloseSessionFixtureTests {
  static let writes: [ClientFrame] = [
    .closeSession(requestId: "close-1", sessionId: "keeper:r-1234567890", force: false),
    .closeSession(requestId: "close-2", sessionId: "keeper:r-1234567890", force: true),
  ]

  @Test func theWritesMatchTheirFixture() throws {
    try GoldenFixture.assert(Self.writes, file: "client-close-session.v1.json")
  }

  @Test func olderHostsCanReadTheRequestIdOfTheUnknownWrite() throws {
    let encoded = try WireCoding.wireEncoder().encode(Self.writes[0])
    #expect(ClientFrame.requestId(inUndecodable: encoded) == "close-1")
  }
}
