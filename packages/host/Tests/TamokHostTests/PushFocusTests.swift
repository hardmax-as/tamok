import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

extension PushPreviewPayloadTests {
  @Test func differentSecretCannotSealAPreviewForTheCommittedPairing() throws {
    let id = PushPreviewKey.generate().id
    let message = try Self.message()
    let direct = try #require(message.payload(for: Self.key, pairingKeyID: id))
    let relay = try #require(message.relayBody(for: Self.key, pairingKeyID: id))
    let focus = PushReference.focus(pairingKeyID: id, sessionReference: PushReference.forSession("zmx:supa-123"))
    #expect(try Self.envelope(direct) == nil)
    let aps = try #require(Self.json(direct)["aps"] as? [String: Any])
    #expect(aps["filter-criteria"] as? String == focus)
    let body = try Self.json(relay)
    #expect(body["focus"] as? String == focus && body["preview"] == nil)
  }

  @Test func directAndRelaySessionCriteriaArePerPairingEvenWithoutPreviews() throws {
    let ref = PushReference.forSession("zmx:supa-123")
    let keys = [Self.key, PushPreviewKey.generate()]
    for key in keys {
      let criterion = PushReference.focus(pairingKeyID: key.id, sessionReference: ref)
      for preview in [nil, Self.content] {
        let message = try Self.message(preview: preview)
        let direct = try #require(message.payload(for: key))
        let aps = try #require(Self.json(direct)["aps"] as? [String: Any])
        #expect(aps["filter-criteria"] as? String == criterion)
        let relay = try #require(message.relayBody(for: key))
        #expect(try Self.json(relay)["focus"] as? String == criterion)
      }
    }
    #expect(PushReference.focus(pairingKeyID: keys[0].id, sessionReference: ref)
      != PushReference.focus(pairingKeyID: keys[1].id, sessionReference: ref))
  }
}
