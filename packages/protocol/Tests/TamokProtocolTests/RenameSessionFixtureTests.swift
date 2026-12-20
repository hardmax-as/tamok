import Foundation
@testable import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct RenameSessionFixtureTests {
  static let writes: [ClientFrame] = [
    .renameSession(requestId: "rename-1", sessionId: "keeper:r-1234567890", title: "Release 0.2.12 polish"),
    .renameSession(requestId: "rename-2", sessionId: "keeper:r-1234567890", title: nil),
  ]

  @Test func theWritesMatchTheirFixture() throws {
    try GoldenFixture.assert(Self.writes, file: "client-rename-session.v1.json")
  }

  @Test func olderHostsCanReadTheRequestIdOfTheUnknownWrite() throws {
    let encoded = try WireCoding.wireEncoder().encode(Self.writes[0])
    #expect(ClientFrame.requestId(inUndecodable: encoded) == "rename-1")
  }

  @Test func sanitizeNormalizesWhitespaceControlCharsAndLength() {
    #expect(SessionRename.sanitize("  Build\n\tFix  \u{0007} ") == "Build Fix")
    #expect(SessionRename.sanitize("   \n\t  ") == nil)
    #expect(SessionRename.sanitize(nil) == nil)
    let long = String(repeating: "a", count: SessionRename.maxTitleCharacters + 25)
    #expect(SessionRename.sanitize(long)?.count == SessionRename.maxTitleCharacters)
  }
}
