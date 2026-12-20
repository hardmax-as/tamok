import Foundation
import TamokProtocol

extension PushNotifier {
  /// Tells every directly reachable phone to remove the delivered alerts for `sessionID`
  /// (`PushPayload.clearMessage`): a silent background push with only the opaque session reference.
  /// Sent even while push is off, because it removes an alert instead of adding one.
  func clearDelivered(_ sessionID: String) async {
    alerted.remove(sessionID)
    if lastSentWithinCooldown(sessionID) {
      clearedInCooldown.insert(sessionID)
    }
    guard let message = PushPayload.clearMessage(sessionID: sessionID, hostName: currentHostName) else { return }
    let results = await sender.broadcast(message, collapseID: nil)
    if !results.isEmpty {
      log("push (clear): " + results.map(\.summary).joined(separator: ", "))
    }
  }
}

extension PushMessage {
  /// The same alert without a sound, delivered passively (no wake, no Focus breakthrough).
  func quiet() -> PushMessage {
    var copy = self
    copy.body.aps.sound = nil
    copy.body.aps.interruptionLevel = "passive"
    copy.apnsPriority = "5"
    return copy
  }
}
