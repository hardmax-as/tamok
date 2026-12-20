import Foundation
@testable import TamokProtocol
import Testing

/// Archiving a finished session. In its own file and fixture so other protocol additions do not touch it.
@Suite(.timeLimit(.minutes(5)))
struct ArchiveSessionFixtureTests {
  static let write = ClientFrame.archiveSession(requestId: "archive-1", sessionId: "zmx:supa-0003")

  @Test func theWriteMatchesItsFixture() throws {
    try GoldenFixture.assert([Self.write], file: "client-archive-session.v1.json")
  }

  @Test func olderHostsCanReadTheRequestIdOfTheUnknownWrite() throws {
    let encoded = try WireCoding.wireEncoder().encode(Self.write)
    #expect(ClientFrame.requestId(inUndecodable: encoded) == "archive-1")
  }
}
