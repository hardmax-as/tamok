#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
import Foundation
@testable import TamokHost
import Testing

/// A keychain where reading one service needs a prompt the run may not show (TAM-35).
private struct ApprovalKeychain: KeychainReading {
  let needsApproval: Set<String>
  let pem: Data

  func genericPassword(service: String, account _: String) throws -> Data {
    if needsApproval.contains(service) {
      throw APNsCredentialsError.needsApproval(service: service)
    }
    return pem
  }
}

@Suite(.timeLimit(.minutes(5)))
struct PushKeychainApprovalTests {
  let pem = Data(P256.Signing.PrivateKey().pemRepresentation.utf8)

  @Test func keepsTheEnvironmentsThatLoadWhenOneNeedsApproval() {
    let keychain = ApprovalKeychain(needsApproval: ["tamok-apns-production"], pem: pem)
    let client = TamokCommandLine.makePushClient(
      APNsSettings(),
      environments: [.sandbox, .production],
      keychain: keychain, transport: FakePushTransport()
    )
    #expect(client?.environments == [.sandbox])
  }

  @Test func pushStaysOffWhenEveryKeyNeedsApproval() {
    let keychain = ApprovalKeychain(needsApproval: ["tamok-apns-production", "tamok-apns-sandbox"], pem: pem)
    let client = TamokCommandLine.makePushClient(
      APNsSettings(),
      environments: [.sandbox, .production],
      keychain: keychain, transport: FakePushTransport()
    )
    #expect(client == nil)
  }

  @Test func theApprovalMessageNamesTheCommandAndNoKeyMaterial() {
    let text = APNsCredentialsError.needsApproval(service: "tamok-apns-sandbox").description
    #expect(text.contains("tamok-host push-test"))
    #expect(text.contains("tamok-apns-sandbox"))
  }
}
