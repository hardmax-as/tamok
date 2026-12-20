import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

/// TAM-30 in the app: the push preview key from pairing is kept and unpairing forgets it. The shared
/// Keychain group itself is tested in `NotificationServiceTests`.
@Suite(.timeLimit(.minutes(5)))
struct PushPreviewKeyAppTests {
  func defaults() -> UserDefaults {
    UserDefaults(suiteName: "tamok-tests-\(UUID().uuidString)") ?? .standard
  }

  @Test func aKeyFromPairingIsKeptAndUnpairingForgetsIt() throws {
    let keys = InMemoryPushPreviewKeyStore()
    let endpoint = try HostEndpoint(userInput: "mac.example.ts.net")
    let model = AppModel(
      credentialStore: InMemoryCredentialStore(
        HostCredentials(endpoint: endpoint, deviceId: "d", token: "t", hostName: "mac")
      ),
      hostStore: InMemoryHostRecordStore(),
      defaults: defaults(),
      pushKeys: keys
    )
    let key = PushPreviewKey.generate()
    model.savePushKey(key)
    model.savePushKey(nil)
    #expect(keys.key(id: key.id) == key)
    model.unpair()
    #expect(keys.key(id: key.id) == nil)
  }
}
