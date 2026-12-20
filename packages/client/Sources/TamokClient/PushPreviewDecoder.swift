import Foundation
import TamokProtocol

/// What the Notification Service Extension does with a push (TAM-30): read `tamok.preview`
/// (`{"v", "kid", "box"}`), find the key with that id, and open the box. Every failure (no preview, an
/// odd shape, an oversized box, an unknown key, a failed tag check) returns nil, and the extension then
/// leaves the generic alert as it arrived. The payload is untrusted: sizes are checked before decoding.
public nonisolated enum PushPreviewDecoder {
  public static func content(
    in userInfo: [AnyHashable: Any],
    key: (String) -> PushPreviewKey?
  ) -> PushPreviewContent? {
    guard let tamok = userInfo["tamok"] as? [String: Any],
          let preview = tamok["preview"] as? [String: Any],
          let version = preview["v"] as? Int,
          let keyId = preview["kid"] as? String, keyId.utf8.count == PushPreviewKey.idLength,
          let box = preview["box"] as? String, box.utf8.count <= PushPreviewCrypto.maxBoxCharacters,
          let found = key(keyId)
    else {
      return nil
    }
    return PushPreviewCrypto.open(PushPreviewEnvelope(version: version, keyId: keyId, box: box), with: found)
  }
}
