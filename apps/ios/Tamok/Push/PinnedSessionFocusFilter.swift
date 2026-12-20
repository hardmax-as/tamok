import AppIntents
import Foundation
import TamokClient
import TamokProtocol

/// iOS evaluates this predicate on the notification's APNs filter-criteria before presentation.
struct PinnedSessionFocusFilter: SetFocusFilterIntent {
  static let title: LocalizedStringResource = "Filter session notifications"
  static let description: IntentDescription? =
    IntentDescription("During this Focus, allow alerts from the sessions you pin in Tamok.")
  @Parameter(title: "Only notify for pinned sessions", default: true)
  var pinnedOnly: Bool

  var displayRepresentation: DisplayRepresentation {
    if pinnedOnly {
      DisplayRepresentation(title: "Pinned sessions only")
    } else {
      DisplayRepresentation(title: "All sessions")
    }
  }

  var appContext: FocusFilterAppContext {
    Self.context(pinnedOnly: pinnedOnly, criteria: UserDefaults.standard.stringArray(forKey: Self.storageKey) ?? [])
  }

  func perform() async throws -> some IntentResult {
    .result()
  }

  static let storageKey = "sessionFocusCriteria"
  static func context(pinnedOnly: Bool, criteria: [String]) -> FocusFilterAppContext {
    FocusFilterAppContext(notificationFilterPredicate: pinnedOnly ? NSPredicate(format: "SELF IN %@", criteria) : nil)
  }

  static func update(pins: Set<String>, pairings: [String: String], defaults: UserDefaults) {
    let criteria = pins.compactMap { pin -> String? in
      guard let key = HostSessionKey(pin), let pairing = pairings[key.hostId] else { return nil }
      return PushReference.focus(pairingKeyID: pairing, sessionReference: PushReference.forSession(key.sessionId))
    }.sorted()
    guard criteria != defaults.stringArray(forKey: storageKey) else { return }
    defaults.set(criteria, forKey: storageKey)
    invalidateFocusFilterAppContext()
  }
}
