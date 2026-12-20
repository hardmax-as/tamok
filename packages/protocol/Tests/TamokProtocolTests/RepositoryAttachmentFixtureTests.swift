import Foundation
@testable import TamokProtocol
import Testing

/// Saving an attachment in the repository. In its own file and fixture so other protocol additions do not touch it.
@Suite(.timeLimit(.minutes(5)))
struct RepositoryAttachmentFixtureTests {
  static let write = ClientFrame.saveRepositoryAttachment(
    requestId: "save-1", sessionId: "zmx:supa-0001", storedName: "20261128-101500-login.png",
    path: "attachments/login.png", target: .init(folder: "/Users/demo/dev/app", identity: "1:2/1:3/1:2"),
    operationId: "5E5E5E5E-0000-4000-8000-0000000000A1"
  )

  @Test func theWriteMatchesItsFixture() throws {
    try GoldenFixture.assert(Self.write, file: "client-save-repository-attachment.v1.json")
  }

  @Test func aPathOnlySaveFromAnOlderPhoneIsRefused() throws {
    let url = GoldenFixtureTests.fixtures.appending(path: "client-store-attachment-in-repository.v1.json")
    let bytes = try Data(contentsOf: url)
    #expect(throws: DecodingError.self) { try WireCoding.decoder().decode(ClientFrame.self, from: bytes) }
    #expect(ClientFrame.requestId(inUndecodable: bytes) == "save-1")
  }

  @Test func theCapabilityHasItsOwnBitAndOlderHostsCanReadTheRequestId() throws {
    #expect(SessionCapabilities.storeAttachmentInRepository.rawValue == 1 << 18)
    #expect(SessionCapabilities.storeAttachmentInRepository.isDisjoint(with: [.park, .liveDraft, .readScreen]))
    let encoded = try WireCoding.wireEncoder().encode(Self.write)
    #expect(ClientFrame.requestId(inUndecodable: encoded) == "save-1")
  }
}
