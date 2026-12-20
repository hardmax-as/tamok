#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
import Foundation
@testable import TamokProtocol
import Testing

/// End-to-end encrypted push previews (TAM-30): the host seals `{title, body}` with the device's key,
/// the phone's Notification Service Extension opens it. Apple only ever sees the envelope.
@Suite(.timeLimit(.minutes(5)))
struct PushPreviewTests {
  static let key = PushPreviewKey(keyData: Data(repeating: 7, count: 32))
  static let content = PushPreviewContent(title: "Claude needs you · tamok", body: "Bash: npm test -- --watch=false")

  @Test func aGeneratedKeyIs32RandomBytesWithADerivedId() throws {
    let first = PushPreviewKey.generate()
    let second = PushPreviewKey.generate()
    #expect(first != second)
    #expect(first.isValid)
    let bytes = try #require(Data(base64Encoded: first.key))
    #expect(bytes.count == 32)
    #expect(first.id.count == PushPreviewKey.idLength)
    #expect(first.id == PushPreviewKey(keyData: bytes).id)
  }

  @Test func keysWithAWrongIdOrLengthAreInvalid() {
    #expect(!PushPreviewKey(id: "0000000000000000", key: Self.key.key).isValid)
    #expect(!PushPreviewKey(id: Self.key.id, key: Data(repeating: 7, count: 16).base64EncodedString()).isValid)
    #expect(!PushPreviewKey(id: Self.key.id, key: "not base64").isValid)
    #expect(PushPreviewKey(id: Self.key.id, key: Self.key.key).isValid)
  }

  @Test func sealThenOpenRoundTrips() throws {
    let envelope = try #require(PushPreviewCrypto.seal(Self.content, with: Self.key))
    #expect(envelope.version == PushPreviewCrypto.version)
    #expect(envelope.keyId == Self.key.id)
    #expect(PushPreviewCrypto.open(envelope, with: Self.key) == Self.content)
  }

  @Test func theEnvelopeCarriesNoPlaintext() throws {
    let envelope = try #require(PushPreviewCrypto.seal(Self.content, with: Self.key))
    let json = try #require(String(bytes: WireCoding.wireEncoder().encode(envelope), encoding: .utf8))
    // Phrases with a space or "·": neither can occur in base64 ciphertext, so a random ciphertext that happens to
    // spell a short word (seen on 6 December 2026: "npm") cannot fail the check.
    #expect(!json.contains("npm test"))
    #expect(!json.contains("· tamok"))
    #expect(!json.contains("Claude needs you"))
  }

  @Test func everyMessageGetsAFreshNonce() throws {
    let first = try #require(PushPreviewCrypto.seal(Self.content, with: Self.key))
    let second = try #require(PushPreviewCrypto.seal(Self.content, with: Self.key))
    #expect(first.box != second.box)
    let nonces = try [first, second].map { try #require(Data(base64Encoded: $0.box)).prefix(12) }
    #expect(nonces[0] != nonces[1])
  }

  @Test func aWrongKeyOrTamperedBoxOpensToNil() throws {
    let envelope = try #require(PushPreviewCrypto.seal(Self.content, with: Self.key))
    let other = PushPreviewKey(keyData: Data(repeating: 8, count: 32))
    #expect(PushPreviewCrypto.open(envelope, with: other) == nil)

    var bytes = try #require(Data(base64Encoded: envelope.box))
    bytes[bytes.count / 2] ^= 0x01
    var tampered = envelope
    tampered.box = bytes.base64EncodedString()
    #expect(PushPreviewCrypto.open(tampered, with: Self.key) == nil)

    var garbage = envelope
    garbage.box = "%%%"
    #expect(PushPreviewCrypto.open(garbage, with: Self.key) == nil)

    var short = envelope
    short.box = Data(repeating: 1, count: 20).base64EncodedString()
    #expect(PushPreviewCrypto.open(short, with: Self.key) == nil)
  }

  /// The key id is authenticated data: a box cannot be replayed under another key id.
  @Test func theKeyIdAndVersionAreAuthenticated() throws {
    let envelope = try #require(PushPreviewCrypto.seal(Self.content, with: Self.key))
    var relabelled = envelope
    relabelled.keyId = "ffffffffffffffff"
    #expect(PushPreviewCrypto.open(relabelled, with: Self.key) == nil)
    var future = envelope
    future.version = 2
    #expect(PushPreviewCrypto.open(future, with: Self.key) == nil)
  }

  @Test func sealCapsTitleAndBody() throws {
    let long = PushPreviewContent(
      title: String(repeating: "t", count: 500),
      body: String(repeating: "😀", count: 2000)
    )
    let envelope = try #require(PushPreviewCrypto.seal(long, with: Self.key))
    #expect(envelope.box.utf8.count <= PushPreviewCrypto.maxBoxCharacters)
    let opened = try #require(PushPreviewCrypto.open(envelope, with: Self.key))
    #expect(opened.title.count <= PushPreviewContent.maxTitleCharacters)
    #expect(opened.body.count <= PushPreviewContent.maxBodyCharacters)
    #expect(opened.body.hasSuffix("…"))
    #expect(opened.body.utf8.count <= PushPreviewContent.maxBodyBytes)
  }

  @Test func capsCountBytesAndStripControlCharacters() {
    let zalgo = "Z" + String(repeating: "\u{0301}", count: 5000)
    let capped = PushPreviewContent(title: "a\u{1B}[31mb\u{0007}", body: zalgo + " tail").capped
    #expect(capped.title == "a [31mb ")
    #expect(capped.body.utf8.count <= PushPreviewContent.maxBodyBytes)
    #expect(capped.body.hasSuffix("…"))
    let worst = PushPreviewContent(
      title: String(repeating: "\"\\\u{0007}", count: 1000),
      body: String(repeating: "\"\\\u{0001}😀", count: 1000)
    )
    #expect(PushPreviewCrypto.seal(worst, with: Self.key) != nil, "capped content always fits the box")
  }

  @Test func anOversizedBoxIsRejectedBeforeDecoding() {
    let envelope = PushPreviewEnvelope(
      version: 1,
      keyId: Self.key.id,
      box: String(repeating: "A", count: PushPreviewCrypto.maxBoxCharacters + 4)
    )
    #expect(PushPreviewCrypto.open(envelope, with: Self.key) == nil)
  }

  /// A fixed vector (fixed key and nonce) pins the format: if this breaks, phones in the field stop
  /// decrypting until they update.
  @Test func theTestVectorStillOpens() throws {
    let url = GoldenFixtureTests.fixtures.appending(path: "push-preview-vector.v1.json")
    let nonce = try ChaChaPoly.Nonce(data: Data(repeating: 1, count: 12))
    let sealed = try #require(PushPreviewCrypto.seal(Self.content, with: Self.key, nonce: nonce))
    let vector = PushPreviewVector(key: Self.key, envelope: sealed, content: Self.content)
    if ProcessInfo.processInfo.environment["TAMOK_RECORD_FIXTURES"] == "1" {
      try WireCoding.encoder().encode(vector).write(to: url)
    }
    let golden = try WireCoding.decoder().decode(PushPreviewVector.self, from: Data(contentsOf: url))
    #expect(golden == vector)
    #expect(PushPreviewCrypto.open(golden.envelope, with: golden.key) == golden.content)
  }

  @Test func actionablePreviewWireFixtureBindsTheSessionRequestAndContent() throws {
    guard case let .snapshot(_, sessions) = GoldenFixtureTests.snapshot,
          var row = sessions.first else { throw CocoaError(.coderInvalidValue) }
    row.pendingPermission?.id = "hook-fixture"
    let binding = try #require(PushActionBinding(row))
    let url = GoldenFixtureTests.fixtures.appending(path: "push-action.v1.json")
    let decoded = try WireCoding.decoder().decode(PushPreviewContent.self, from: Data(contentsOf: url))
    #expect(decoded == PushPreviewContent(title: "Generic", body: "Generic", action: binding))
  }

  @Test func theSimulatorTestKeyIsStableAndValid() {
    #expect(PushPreviewKey.simulatorTest.isValid)
    #expect(PushPreviewKey.simulatorTest == PushPreviewKey.simulatorTest)
    #expect(PushPreviewKey.simulatorTest.id.count == PushPreviewKey.idLength)
  }
}

/// `push-preview-vector.v1.json`: a key, a sealed envelope and the content it must open to.
struct PushPreviewVector: Codable, Equatable {
  var key: PushPreviewKey
  var envelope: PushPreviewEnvelope
  var content: PushPreviewContent
}
