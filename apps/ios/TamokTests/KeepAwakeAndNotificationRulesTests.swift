import Foundation
@testable import Tamok
import TamokClient
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct KeepAwakeAndNotificationRulesTests {
  @Test func keepAwakeIndicatorOnlyActivatesWhenLiveAndTrue() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let baseline = ConnectionPill.make(
      state: .live, pairedName: "Studio",
      hostStatus: HostStatus(hostName: "Studio", power: nil, asOf: now),
      latency: nil, isDemo: false
    )
    let active = ConnectionPill.make(
      state: .live, pairedName: "Studio",
      hostStatus: HostStatus(hostName: "Studio", power: nil, asOf: now, keepAwakeActive: true),
      latency: nil, isDemo: false
    )
    #expect(!baseline.keepAwakeActive)
    #expect(active.keepAwakeActive)
  }

  @Test func notificationRulesEditorProducesValidSettingChanges() throws {
    let keepAwake = NotificationRulesEditor.keepAwakeChange(.whileWorking)
    #expect(keepAwake.key == HostSettingKey.keepAwakeMode)

    let prefs = NotificationRulesEditor.togglingMutedRepo(
      "/Users/example/dev/project/",
      in: NotificationPreferences(tier: .needsYouOnly, approvalPriority: .active, donePriority: .passive)
    )
    let change = try #require(NotificationRulesEditor.preferencesChange(prefs))
    #expect(change.key == HostSettingKey.notificationPreferences)
    #expect(NotificationRulesEditor.summary(for: prefs) == "Needs you only · 1 muted")
  }

  @Test func pinnedOnlySyncsHostScopedOrdinaryPinsFromStoredSet() throws {
    let stored = StoredSet.encode([
      HostSessionKey(hostId: "mac-1", sessionId: "zmx:alpha").text,
      HostSessionKey(hostId: "mac-2", sessionId: "zmx:beta").text,
    ])
    let synced = NotificationRulesEditor.syncingPinnedSessions(
      from: stored,
      hostId: "mac-1",
      in: NotificationPreferences(tier: .pinnedOnly)
    )
    #expect(synced.pinnedSessionIds == ["zmx:alpha"])

    let update = try #require(NotificationRulesEditor.pinnedSyncChangeIfNeeded(
      storedPinned: "",
      hostId: "mac-1",
      current: synced
    ))
    if case let .string(raw) = update.value {
      #expect(NotificationPreferences.validateSettingValue(raw)?.pinnedSessionIds == [])
    } else {
      Issue.record("Expected string value")
    }
  }
}
