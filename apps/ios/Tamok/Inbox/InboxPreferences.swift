import SwiftUI
import TamokClient

/// Where the inbox's per-device choices live (`@AppStorage`, TAM-22 and TAM-43). UI tests start from the defaults
/// with the Debug-only `-TamokResetInboxViews YES`, which removes them at launch. (A launch argument such as
/// `-inboxMode status` would pin the value for the whole run: writes go to the app's domain, but reads keep
/// returning the argument.)
enum InboxStorageKey {
  /// `InboxMode.rawValue`.
  static let mode = "inboxMode"
  /// `InboxSort.rawValue`.
  static let sort = "inboxSort"
  /// Pinned session ids (`StoredSet`).
  static let pinned = "pinnedSessions"
  static let manualOrder = "inboxManualOrder"
  /// Favourite repo ids (`StoredSet`).
  static let favourites = "favouriteRepos"
  /// Group ids whose collapsed state differs from their default (`StoredSet`).
  static let toggledGroups = "toggledGroups"
  /// Whether the session view's live card shows the screen lines. A new key (was `liveCardCollapsed`), so
  /// everyone starts collapsed.
  static let liveCardExpanded = "liveCardExpanded"

  /// A fresh key ignores earlier expansion preferences; the running summary remains visible when collapsed.
  static let subagentsExpanded = "subagentsExpandedV2"

  /// Whether the inbox's Today card shows the day's figures instead of its one-line summary.
  static let todayCardExpanded = "todayCardExpanded"

  /// Opt-in CPU and memory readout on inbox session cards (default off to keep cards quiet).
  static let showRowResources = "showRowResources"

  /// Whether the inbox shows only active sessions (`InboxActiveFilterBar`); off by default.
  static let activeOnly = "inboxActiveOnly"

  /// The session composer's live typing switch (TAM-133) is reset with them, so it starts on.
  static let all = [
    mode, sort, pinned, manualOrder, favourites, toggledGroups, liveCardExpanded, subagentsExpanded, todayCardExpanded,
    showRowResources, activeOnly, LiveTypingSetting.storageKey,
  ]

  /// UI tests only: forget every choice when launched with `-TamokResetInboxViews YES`.
  static func resetForUITestsIfAsked(_ defaults: UserDefaults = .standard) {
    #if DEBUG
      guard defaults.bool(forKey: "TamokResetInboxViews") else { return }
      all.forEach(defaults.removeObject(forKey:))
    #endif
  }
}

/// The pin control in a session's header: the same stored set as a row's long-press menu.
struct PinButton: View {
  let sessionId: String
  @AppStorage(InboxStorageKey.pinned) private var pinned = ""

  var body: some View {
    let isPinned = StoredSet.decode(pinned).contains(sessionId)
    Button {
      pinned = StoredSet.toggled(sessionId, in: pinned)
    } label: {
      Image(systemName: isPinned ? "pin.slash" : "pin")
        .font(.system(size: 14, weight: .medium))
        .frame(width: 30, height: 30)
        .controlGlass(interactive: true)
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(isPinned ? "Unpin" : "Pin")
    .accessibilityIdentifier("session-pin-button")
    .accessibilityValue(isPinned ? "Pinned" : "Not pinned")
  }
}
