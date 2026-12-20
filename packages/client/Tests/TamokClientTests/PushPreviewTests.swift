import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

/// TAM-30 on the phone: what the Notification Service Extension does with `tamok.preview`, and how the
/// app receives and keeps its push preview key. Keys here are generated in the test.
@Suite(.timeLimit(.minutes(5)))
struct PushPreviewDecoderTests {
  static let key = PushPreviewKey.generate()
  static let content = PushPreviewContent(title: "Claude needs you · tamok", body: "Bash: npm test")

  /// A payload in the host's shape, decoded the way iOS hands it to the extension (`userInfo`).
  static func userInfo(_ envelope: PushPreviewEnvelope?) throws -> [AnyHashable: Any] {
    var tamok: [String: Any] = ["host": "example-mac", "session": PushReference.forSession("zmx:a")]
    if let envelope {
      tamok["preview"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(envelope))
    }
    let payload: [String: Any] = [
      "aps": ["alert": ["title": "Claude needs you", "body": "on example-mac"], "mutable-content": 1],
      "tamok": tamok,
    ]
    let data = try JSONSerialization.data(withJSONObject: payload)
    return try #require(JSONSerialization.jsonObject(with: data) as? [AnyHashable: Any])
  }

  static func sealed(_ content: PushPreviewContent = content, key: PushPreviewKey = key) throws -> PushPreviewEnvelope {
    try #require(PushPreviewCrypto.seal(content, with: key))
  }

  func decode(_ userInfo: [AnyHashable: Any], keys: [PushPreviewKey] = [key]) -> PushPreviewContent? {
    PushPreviewDecoder.content(in: userInfo) { id in keys.first { $0.id == id } }
  }

  @Test func decryptsThePreviewWithTheMatchingKey() throws {
    let other = PushPreviewKey.generate()
    #expect(try decode(Self.userInfo(Self.sealed()), keys: [other, Self.key]) == Self.content)
  }

  @Test func anUnknownOrWrongKeyLeavesTheGenericAlert() throws {
    #expect(try decode(Self.userInfo(Self.sealed()), keys: []) == nil)
    let impostor = PushPreviewKey(keyData: Data(repeating: 9, count: 32))
    var envelope = try Self.sealed()
    envelope.keyId = impostor.id
    #expect(try decode(Self.userInfo(envelope), keys: [impostor]) == nil)
  }

  @Test func badCiphertextLeavesTheGenericAlert() throws {
    var tampered = try Self.sealed()
    var bytes = try #require(Data(base64Encoded: tampered.box))
    bytes[bytes.count - 1] ^= 0xFF
    tampered.box = bytes.base64EncodedString()
    #expect(try decode(Self.userInfo(tampered)) == nil)

    var garbage = try Self.sealed()
    garbage.box = "not base64 at all"
    #expect(try decode(Self.userInfo(garbage)) == nil)

    var huge = try Self.sealed()
    huge.box = String(repeating: "A", count: 1_000_000)
    #expect(try decode(Self.userInfo(huge)) == nil)
  }

  @Test func payloadsWithoutAWellFormedPreviewAreIgnored() throws {
    #expect(try decode(Self.userInfo(nil)) == nil)
    #expect(decode(["tamok": ["preview": "x"]]) == nil)
    #expect(decode(["tamok": ["preview": ["v": 1, "kid": 42, "box": "AAAA"]]]) == nil)
    #expect(decode(["tamok": "x"]) == nil)
    #expect(decode(["aps": ["alert": "hi"]]) == nil)
    #expect(decode([:]) == nil)
  }

  /// The host's fixed test vector (packages/protocol/Fixtures) opens here too: same format on both ends.
  @Test func theProtocolTestVectorDecodes() throws {
    let url = URL(filePath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appending(path: "protocol/Fixtures/push-preview-vector.v1.json")
    let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    let keyJSON = try #require(json["key"] as? [String: String])
    let key = PushPreviewKey(id: keyJSON["id"] ?? "", key: keyJSON["key"] ?? "")
    let payload: [AnyHashable: Any] = ["tamok": ["preview": json["envelope"] as Any]]
    let content = try #require(json["content"] as? [String: String])
    let expected = PushPreviewContent(title: content["title"] ?? "", body: content["body"] ?? "")
    #expect(decode(payload, keys: [key]) == expected)
  }

  @Test func theDecodedTextIsCapped() throws {
    let long = PushPreviewContent(title: String(repeating: "t", count: 400), body: String(repeating: "b", count: 900))
    let decoded = try #require(try decode(Self.userInfo(Self.sealed(long))))
    #expect(decoded.title.count <= PushPreviewContent.maxTitleCharacters)
    #expect(decoded.body.count <= PushPreviewContent.maxBodyCharacters)
  }
}

@Suite(.timeLimit(.minutes(5)))
struct PushPreviewKeyStoreTests {
  @Test func keepsValidKeysByIdAndForgetsThemAll() throws {
    let store = InMemoryPushPreviewKeyStore()
    let first = PushPreviewKey.generate()
    let second = PushPreviewKey.generate()
    try store.save(first)
    try store.save(second)
    try store.save(first)
    #expect(store.key(id: first.id) == first)
    #expect(store.key(id: second.id) == second)
    #expect(store.key(id: "0123456789abcdef") == nil)
    #expect(throws: PushPreviewKeyStoreError.invalidKey) {
      try store.save(PushPreviewKey(id: first.id, key: "AAAA"))
    }
    try store.deleteAll()
    #expect(store.key(id: first.id) == nil)
  }
}

@Suite(.timeLimit(.minutes(5)))
struct HostConnectionPushKeyTests {
  @Test func aPushKeyFromTheHostIsHandedToTheApp() async {
    let key = PushPreviewKey.generate()
    let factory = FakeHostFactory { _, _ in .snapshot(seq: 1, sessions: []) }
    let store = HostStore()
    let received = ReceivedKeys()
    let connection = HostConnection(
      store: store,
      deviceId: "device-1",
      configuration: Fixtures.fast,
      onPushKey: { await received.append($0) },
      makeTransport: { factory.make() }
    )
    await connection.start()
    #expect(await eventually { store.connection == .live })
    await factory.all[0].deliver(.pushKey(PushPreviewKey(id: key.id, key: "AAAA")))
    await factory.all[0].deliver(.pushKey(key))
    #expect(await eventually { await received.keys == [key] })
    await connection.stop()
  }
}

actor ReceivedKeys {
  private(set) var keys: [PushPreviewKey] = []

  func append(_ key: PushPreviewKey) {
    keys.append(key)
  }
}
