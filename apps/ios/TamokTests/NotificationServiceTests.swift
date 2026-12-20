import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing
import UserNotifications

/// The Notification Service Extension's own class (compiled into this bundle too), run against the real
/// shared Keychain group in the signed app. `xcrun simctl push` does not start the extension in the
/// Simulator (Xcode 27.2, docs/versions/2026-11-28-nse-keychain-simulator.md), so this is where its code
/// path is exercised end to end: Keychain lookup, decryption, replacement, and the fallback. Serialized,
/// because every test here uses the one shared Keychain service.
@Suite(.timeLimit(.minutes(5)), .serialized)
struct NotificationServiceTests {
  static let generic = (title: "Claude needs you", body: "on example-mac")

  func request(preview: PushPreviewEnvelope?) throws -> UNNotificationRequest {
    let content = UNMutableNotificationContent()
    content.title = Self.generic.title
    content.body = Self.generic.body
    var tamok: [String: Any] = ["host": "example-mac", "session": PushReference.forSession("zmx:a")]
    if let preview {
      tamok["preview"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(preview))
    }
    content.userInfo = ["tamok": tamok]
    return UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
  }

  func deliver(_ request: UNNotificationRequest) -> UNNotificationContent? {
    var delivered: UNNotificationContent?
    NotificationService().didReceive(request) { delivered = $0 }
    return delivered
  }

  /// The Info.plist names the shared group with the team prefix expanded, and the app's entitlement lets
  /// it write there. If this fails, the extension can never find a key.
  @Test func theSharedKeychainGroupIsUsable() throws {
    let store = try #require(KeychainPushPreviewKeyStore.fromBundle(.main))
    #expect(store.accessGroup?.hasSuffix(".com.hardmax.tamok.push") == true)
    #expect(store.accessGroup?.contains("$(") == false)
    let key = PushPreviewKey.generate()
    try store.save(key)
    #expect(store.key(id: key.id) == key)
    try store.deleteAll()
    #expect(store.key(id: key.id) == nil)
  }

  @Test func replacesTitleAndBodyWithTheDecryptedPreview() throws {
    let keys = try #require(KeychainPushPreviewKeyStore.fromBundle(.main))
    let key = PushPreviewKey.generate()
    try keys.save(key)
    defer { try? keys.deleteAll() }
    let sealed = try #require(PushPreviewCrypto.seal(
      PushPreviewContent(title: "Claude needs you · tamok", body: "Bash: npm test"),
      with: key
    ))
    let delivered = try #require(try deliver(request(preview: sealed)))
    #expect(delivered.title == "Claude needs you · tamok")
    #expect(delivered.body == "Bash: npm test")
    #expect(delivered.attachments.map(\.identifier) == ["agent-claude"])
    #expect(delivered.userInfo["tamok"] != nil)
  }

  @Test func marksOnlyTheAgentInTheDecryptedSessionHeading() throws {
    let keys = try #require(KeychainPushPreviewKeyStore.fromBundle(.main))
    let key = PushPreviewKey.generate()
    try keys.save(key)
    defer { try? keys.deleteAll() }
    for (title, expected) in [
      ("Codex failed · Claude", ["agent-codex"]), ("OpenCode is done", ["agent-opencode"]),
      ("Agent needs you · Codex", []), ("Tamok test", []), ("Claude usage window", []),
    ] {
      let preview = PushPreviewContent(title: title, body: "Claude needs you")
      let sealed = try #require(PushPreviewCrypto.seal(preview, with: key))
      let delivered = try #require(try deliver(request(preview: sealed)))
      #expect(delivered.title == title)
      #expect(delivered.attachments.map(\.identifier) == expected)
    }
  }

  @Test func leavesTheGenericAlertWhenTheKeyIsMissingOrTheBoxIsBad() throws {
    let keys = try #require(KeychainPushPreviewKeyStore.fromBundle(.main))
    try keys.deleteAll()
    let unknown = PushPreviewKey.generate()
    let secret = PushPreviewContent(title: "secret", body: "secret")
    let sealed = try #require(PushPreviewCrypto.seal(secret, with: unknown))
    for request in try [request(preview: sealed), request(preview: nil)] {
      let delivered = try #require(deliver(request))
      #expect(delivered.attachments.isEmpty)
      #expect(delivered.title == Self.generic.title)
      #expect(delivered.body == Self.generic.body)
    }

    try keys.save(unknown)
    defer { try? keys.deleteAll() }
    var tampered = sealed
    tampered.box = String(tampered.box.reversed())
    let delivered = try #require(try deliver(request(preview: tampered)))
    #expect(delivered.title == Self.generic.title)
    #expect(delivered.attachments.isEmpty)
  }
}
