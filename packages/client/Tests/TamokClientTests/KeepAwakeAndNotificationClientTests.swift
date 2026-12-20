import Foundation
@testable import TamokClient
import TamokProtocol
import Testing

/// Client tests for Keep Awake (`TAM-243`) and granular notification rules (`TAM-255`).
@Suite(.timeLimit(.minutes(5)))
struct KeepAwakeAndNotificationClientTests {
  @Test func sanitizerCapsNotificationPreferencesListsAndNormalizesPaths() {
    let raw = NotificationPreferences(
      tier: .pinnedOnly,
      approvalPriority: .active,
      donePriority: .passive,
      minimumDoneSeconds: 0,
      mutedSessionIds: (0 ..< 250).map { "session-\($0)" } + ["bad\nline", "   "],
      mutedRepoPaths: ["/Users/example/repo///", "/Users/example/repo", "  "]
    )
    let settings = HostSettings(
      hostName: "Studio",
      pushEnabled: true,
      pushDone: true,
      pushPreview: true,
      pushLimits: false,
      njunisEnabled: false,
      asOf: Date(timeIntervalSince1970: 0),
      keepAwakeMode: .whileWorking,
      notificationPreferences: raw
    )
    let clean = HostSettingsSanitizer.sanitized(settings)
    #expect(clean.keepAwakeMode == .whileWorking)
    #expect(clean.notificationPreferences?.minimumDoneSeconds == nil)
    #expect(clean.notificationPreferences?.mutedSessionIds.count == NotificationPreferences.maxMutedEntries)
    #expect(clean.notificationPreferences?.mutedRepoPaths == ["/Users/example/repo"])
  }

  @Test func connectionPillShowsKeepAwakeOnlyWhenLiveAndActive() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let power = HostPower(onACPower: true, batteryPercent: 90, charging: false)

    let absent = ConnectionPill.make(
      state: .live, pairedName: "Mac",
      hostStatus: HostStatus(hostName: "Mac", power: power, asOf: now),
      latency: .milliseconds(12), isDemo: false
    )
    let inactive = ConnectionPill.make(
      state: .live, pairedName: "Mac",
      hostStatus: HostStatus(hostName: "Mac", power: power, asOf: now, keepAwakeActive: false),
      latency: .milliseconds(12), isDemo: false
    )
    let active = ConnectionPill.make(
      state: .live, pairedName: "Mac",
      hostStatus: HostStatus(hostName: "Mac", power: power, asOf: now, keepAwakeActive: true),
      latency: .milliseconds(12), isDemo: false
    )
    let dropped = ConnectionPill.make(
      state: .offline(since: now, reason: "Lost"), pairedName: "Mac",
      hostStatus: HostStatus(hostName: "Mac", power: power, asOf: now, keepAwakeActive: true),
      latency: nil, isDemo: false
    )

    #expect(absent == inactive)
    #expect(!absent.keepAwakeActive)
    #expect(!absent.accessibilityLabel.contains("Keep awake"))
    #expect(active.keepAwakeActive)
    #expect(active.accessibilityLabel.contains("Keep awake"))
    #expect(!dropped.keepAwakeActive)
  }

  @Test func notificationRulesEditorMutatesAndFormatsPreferences() throws {
    let change = NotificationRulesEditor.keepAwakeChange(.always)
    #expect(change == SettingChange(key: HostSettingKey.keepAwakeMode, value: .string("always")))

    #expect(NotificationRulesEditor.minimumDoneLabel(0) == "Any")
    #expect(NotificationRulesEditor.minimumDoneLabel(60) == "1 min")
    #expect(NotificationRulesEditor.minimumDoneLabel(300) == "5 min")
    #expect(NotificationRulesEditor.minimumDoneLabel(900) == "15 min")

    var prefs = NotificationPreferences(tier: .needsYouOnly, minimumDoneSeconds: 300)
    #expect(NotificationRulesEditor.pickerDuration(for: prefs) == 300)
    #expect(NotificationRulesEditor.summary(for: prefs) == "Needs you only")

    prefs = NotificationRulesEditor.togglingMutedSession("zmx:s1", in: prefs)
    prefs = NotificationRulesEditor.togglingMutedRepo("/Users/example/dev/app/", in: prefs)
    #expect(prefs.mutedSessionIds == ["zmx:s1"])
    #expect(prefs.mutedRepoPaths == ["/Users/example/dev/app"])
    #expect(NotificationRulesEditor.summary(for: prefs) == "Needs you only · 2 muted")
    #expect(NotificationRulesEditor.repoDisplayName("/Users/example/dev/app/") == "app")

    let prefsChange = try #require(NotificationRulesEditor.preferencesChange(prefs))
    #expect(prefsChange.key == HostSettingKey.notificationPreferences)
    if case let .string(raw) = prefsChange.value {
      #expect(NotificationPreferences.validateSettingValue(raw) == prefs)
    } else {
      Issue.record("Expected string setting value")
    }

    prefs = NotificationRulesEditor.togglingMutedSession("zmx:s1", in: prefs)
    prefs = NotificationRulesEditor.togglingMutedRepo("/Users/example/dev/app", in: prefs)
    #expect(prefs.mutedSessionIds.isEmpty && prefs.mutedRepoPaths.isEmpty)
  }

  @Test func demoHostUpdatesKeepAwakeAndNotificationPreferences() async throws {
    let settings = DemoScript.hostSettings(at: Date(timeIntervalSince1970: 0))
    #expect(settings.keepAwakeMode == .off)
    #expect(settings.notificationPreferences == .default)

    let store = HostStore()
    let demo = DemoHost(stepDelay: .milliseconds(20))
    let connection = HostConnection(
      store: store, deviceId: "demo", configuration: Fixtures.fast, makeTransport: demo.transportFactory()
    )
    await connection.start()
    defer { Task { await connection.stop() } }
    #expect(await eventually { store.connection == .live })
    try await connection.readSettings()
    #expect(store.hostSettings?.keepAwakeMode == .off)

    let updatedPrefs = NotificationPreferences(tier: .pinnedOnly, donePriority: .passive, minimumDoneSeconds: 60)
    let prefsChange = try #require(NotificationRulesEditor.preferencesChange(updatedPrefs))
    try await connection.updateSettings([NotificationRulesEditor.keepAwakeChange(.whileWorking), prefsChange])
    #expect(store.hostSettings?.keepAwakeMode == .whileWorking)
    #expect(store.hostSettings?.notificationPreferences == updatedPrefs)
  }

  @Test func pinnedSessionSyncFiltersToHostAndDetectsPinChanges() throws {
    let stored = StoredSet.encode([
      HostSessionKey(hostId: "host-a", sessionId: "zmx:s2").text,
      HostSessionKey(hostId: "host-a", sessionId: "zmx:s1").text,
      HostSessionKey(hostId: "host-b", sessionId: "zmx:other").text,
    ])
    #expect(NotificationRulesEditor.pinnedSessionIds(from: stored, hostId: "host-a") == ["zmx:s1", "zmx:s2"])
    #expect(NotificationRulesEditor.pinnedSessionIds(from: stored, hostId: "host-b") == ["zmx:other"])

    let allTier = NotificationPreferences(tier: .all)
    #expect(NotificationRulesEditor.pinnedSyncChangeIfNeeded(
      storedPinned: stored, hostId: "host-a", current: allTier
    ) == nil)

    let pinnedTier = NotificationPreferences(tier: .pinnedOnly)
    let change = try #require(NotificationRulesEditor.pinnedSyncChangeIfNeeded(
      storedPinned: stored, hostId: "host-a", current: pinnedTier
    ))
    guard case let .string(raw) = change.value else {
      Issue.record("Expected encoded notification preferences")
      return
    }
    let decoded = try #require(NotificationPreferences.validateSettingValue(raw))
    #expect(decoded.pinnedSessionIds == ["zmx:s1", "zmx:s2"])
    #expect(NotificationRulesEditor.pinnedSyncChangeIfNeeded(
      storedPinned: stored, hostId: "host-a", current: decoded
    ) == nil)

    // Unpinning all sessions on host-a emits an explicit empty array so stale pins clear on host.
    let cleared = try #require(NotificationRulesEditor.pinnedSyncChangeIfNeeded(
      storedPinned: "", hostId: "host-a", current: decoded
    ))
    if case let .string(clearedRaw) = cleared.value {
      #expect(NotificationPreferences.validateSettingValue(clearedRaw)?.pinnedSessionIds == [])
    } else {
      Issue.record("Expected encoded notification preferences")
    }
  }

  @Test func scopedRulesEditorResolvesHierarchyAndOneShotDone() {
    let repo = "/Users/example/dev/tamok"
    let worktree = "/Users/example/.supacode/repos/tamok/feat-push"
    var prefs = NotificationPreferences(tier: .needsYouOnly)

    prefs = NotificationRulesEditor.settingRepoRule(.all, for: repo + "/", in: prefs)
    #expect(NotificationRulesEditor.explicitRepoRule(for: repo, in: prefs) == .all)
    #expect(NotificationRulesEditor.effectiveRule(
      sessionId: "keeper_r-12345678", worktreePath: worktree, repoPath: repo, in: prefs
    )?.mode == .all)
    #expect(NotificationRulesEditor.effectiveRule(
      sessionId: "keeper_r-12345678", worktreePath: worktree, repoPath: repo, in: prefs
    )?.source == .repo)

    prefs = NotificationRulesEditor.settingWorktreeRule(.muted, for: worktree, in: prefs)
    #expect(NotificationRulesEditor.effectiveRule(
      sessionId: "keeper_r-12345678", worktreePath: worktree, repoPath: repo, in: prefs
    )?.mode == .muted)
    #expect(NotificationRulesEditor.effectiveRule(
      sessionId: "keeper_r-12345678", worktreePath: worktree, repoPath: repo, in: prefs
    )?.source == .worktree)

    prefs = NotificationRulesEditor.settingSessionRule(.all, for: "r-12345678", in: prefs)
    #expect(NotificationRulesEditor.effectiveRule(
      sessionId: "keeper_r-12345678", worktreePath: worktree, repoPath: repo, in: prefs
    )?.mode == .all)
    #expect(NotificationRulesEditor.effectiveRule(
      sessionId: "keeper_r-12345678", worktreePath: worktree, repoPath: repo, in: prefs
    )?.source == .session)

    prefs = NotificationRulesEditor.togglingNotifyOnceDone(for: "r-12345678", in: prefs)
    #expect(NotificationRulesEditor.isNotifyOnceDoneArmed(for: "keeper_r-12345678", in: prefs))
    #expect(NotificationRulesEditor.summary(for: prefs) == "Needs you only · 3 rules · 1 ping")

    prefs = NotificationRulesEditor.togglingNotifyOnceDone(for: "keeper_r-12345678", in: prefs)
    #expect(!NotificationRulesEditor.isNotifyOnceDoneArmed(for: "keeper_r-12345678", in: prefs))
  }
}
