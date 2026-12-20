import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Deterministic tests for granular notification tiers, per-event priorities, mute lists,
/// and minimum Done duration (`TAM-255`). Never reads Keychain or calls real APNs.
@Suite(.timeLimit(.minutes(5)))
struct NotificationPolicyTests {
  private func makeSession(
    id: String = "zmx:s1",
    state: SessionState = .working,
    repoRoot: String? = "/Users/example/dev/app",
    cwd: String? = "/Users/example/dev/app"
  ) -> SessionSummary {
    SessionSummary(
      id: id,
      title: "app: work",
      agent: "claude",
      source: "zmx",
      cwd: cwd,
      state: state,
      statusSource: .hook,
      updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
      repoRoot: repoRoot
    )
  }

  @Test func evaluatorEnforcesTiersAndMinimumDoneThreshold() {
    let session = makeSession()

    // Default (.all): approvals are time-sensitive, done is active after 10s.
    let approval = NotificationPolicyEvaluator.evaluate(
      event: .needsYou, session: session, isPinned: false, preferences: .default
    )
    #expect(approval == NotificationDeliveryDecision(
      interruptionLevel: "time-sensitive", sound: "default", apnsPriority: "10"
    ))
    let done = NotificationPolicyEvaluator.evaluate(
      event: .done(workedFor: 12), session: session, isPinned: false, preferences: .default
    )
    #expect(done == NotificationDeliveryDecision(interruptionLevel: "active", sound: "default", apnsPriority: "10"))

    // .needsYouOnly allows approvals/failures and suppresses Done/CI.
    let needsOnly = NotificationPreferences(tier: .needsYouOnly)
    #expect(NotificationPolicyEvaluator.evaluate(
      event: .needsYou, session: session, isPinned: false, preferences: needsOnly
    ) != nil)
    #expect(NotificationPolicyEvaluator.evaluate(
      event: .failed, session: session, isPinned: false, preferences: needsOnly
    ) != nil)
    #expect(NotificationPolicyEvaluator.evaluate(
      event: .done(workedFor: 600), session: session, isPinned: false, preferences: needsOnly
    ) == nil)
    #expect(NotificationPolicyEvaluator.evaluate(
      event: .ciFailed, session: session, isPinned: false, preferences: needsOnly
    ) == nil)

    // .pinnedOnly restricts to pinned sessions.
    let pinnedOnly = NotificationPreferences(tier: .pinnedOnly)
    #expect(NotificationPolicyEvaluator.evaluate(
      event: .needsYou, session: session, isPinned: false, preferences: pinnedOnly
    ) == nil)
    #expect(NotificationPolicyEvaluator.evaluate(
      event: .needsYou, session: session, isPinned: true, preferences: pinnedOnly
    ) != nil)

    // Minimum Done duration suppresses short work and permits work at/above threshold.
    let fiveMinutes = NotificationPreferences(minimumDoneSeconds: 300)
    #expect(NotificationPolicyEvaluator.evaluate(
      event: .done(workedFor: 299), session: session, isPinned: false, preferences: fiveMinutes
    ) == nil)
    #expect(NotificationPolicyEvaluator.evaluate(
      event: .done(workedFor: 300), session: session, isPinned: false, preferences: fiveMinutes
    ) != nil)
    #expect(NotificationPolicyEvaluator.evaluate(
      event: .done(workedFor: nil), session: session, isPinned: false, preferences: fiveMinutes
    ) == nil)
  }

  @Test func evaluatorEnforcesMuteRulesAndPriorityMapping() {
    let session = makeSession(
      id: "zmx:noisy",
      repoRoot: "/Users/example/dev/monorepo",
      cwd: "/Users/example/dev/monorepo/packages/web"
    )
    let other = makeSession(id: "zmx:other", repoRoot: "/Users/example/dev/other", cwd: "/Users/example/dev/other")

    // Session mute suppresses only that session.
    let mutedSession = NotificationPreferences(mutedSessionIds: ["zmx:noisy"])
    #expect(NotificationPolicyEvaluator.evaluate(
      event: .needsYou, session: session, isPinned: true, preferences: mutedSession
    ) == nil)
    #expect(NotificationPolicyEvaluator.evaluate(
      event: .needsYou, session: other, isPinned: false, preferences: mutedSession
    ) != nil)

    // Repo mute suppresses exact repoRoot and nested worktree cwd, normalizing trailing slash.
    let mutedRepo = NotificationPreferences(mutedRepoPaths: ["/Users/example/dev/monorepo/"])
    #expect(NotificationPolicyEvaluator.evaluate(
      event: .failed, session: session, isPinned: true, preferences: mutedRepo
    ) == nil)
    let nestedWorktree = makeSession(id: "zmx:wt", repoRoot: nil, cwd: "/Users/example/dev/monorepo/sub")
    #expect(NotificationPolicyEvaluator.evaluate(
      event: .needsYou, session: nestedWorktree, isPinned: true, preferences: mutedRepo
    ) == nil)
    #expect(NotificationPolicyEvaluator.evaluate(
      event: .needsYou, session: other, isPinned: false, preferences: mutedRepo
    ) != nil)

    // Priority mapping onto APNs interruption-level, sound, and apns-priority.
    #expect(NotificationPolicyEvaluator.delivery(for: .timeSensitive)
      == NotificationDeliveryDecision(interruptionLevel: "time-sensitive", sound: "default", apnsPriority: "10"))
    #expect(NotificationPolicyEvaluator.delivery(for: .active)
      == NotificationDeliveryDecision(interruptionLevel: "active", sound: "default", apnsPriority: "10"))
    #expect(NotificationPolicyEvaluator.delivery(for: .passive)
      == NotificationDeliveryDecision(interruptionLevel: "passive", sound: nil, apnsPriority: "5"))
    #expect(NotificationPolicyEvaluator.delivery(for: .silent) == nil)
  }

  @Test func pushNotifierAppliesPrioritiesTiersMuteAndPreservesFocusFilter() async throws {
    let clock = TestClock()
    let (store, _) = try await PushFixtures.store()
    let transport = FakePushTransport()
    let prefs = NotificationPreferences(
      tier: .pinnedOnly, approvalPriority: .timeSensitive, donePriority: .passive,
      minimumDoneSeconds: 60, mutedSessionIds: ["zmx:muted"], mutedRepoPaths: ["/Users/example/dev/muted-repo"]
    )
    let notifier = PushNotifier(
      hostName: "studio", sender: PushSender(devices: store, client: PushFixtures.client(transport, clock: clock)),
      pushDone: true, notificationPreferences: prefs, isPinned: { $0 == "zmx:pinned" },
      now: { clock.now }, log: { _ in }
    )
    await notifier.handle(.snapshot(seq: 0, sessions: [
      makeSession(id: "zmx:pinned", state: .working),
      makeSession(id: "zmx:unpinned", state: .working),
      makeSession(id: "zmx:muted", state: .working),
    ]))
    let unpinnedHit = await notifier.handle(
      .sessionUpdated(seq: 1, session: makeSession(id: "zmx:unpinned", state: .needsYou(reason: .permission)))
    )
    let mutedHit = await notifier.handle(
      .sessionUpdated(seq: 2, session: makeSession(id: "zmx:muted", state: .needsYou(reason: .permission)))
    )
    #expect(unpinnedHit == nil && mutedHit == nil && transport.requests.isEmpty)

    clock.advance(30)
    #expect(await notifier.handle(.sessionUpdated(seq: 3, session: makeSession(id: "zmx:pinned", state: .idle))) == nil)
    #expect(transport.requests.isEmpty)

    await notifier.handle(.sessionUpdated(seq: 4, session: makeSession(id: "zmx:pinned", state: .working)))
    clock.advance(65)
    let done = await notifier.handle(.sessionUpdated(seq: 5, session: makeSession(id: "zmx:pinned", state: .idle)))
    #expect(done == .done)
    let passiveReq = try #require(transport.requests.last)
    let passiveAPS = try apsDictionary(from: passiveReq)
    #expect(passiveReq.headers["apns-priority"] == "5" && passiveAPS["interruption-level"] as? String == "passive")
    #expect(passiveAPS["sound"] == nil && (passiveAPS["filter-criteria"] as? String)?.isEmpty == false)

    clock.advance(601)
    let urgent = await notifier.handle(
      .sessionUpdated(seq: 6, session: makeSession(id: "zmx:pinned", state: .needsYou(reason: .permission)))
    )
    #expect(urgent == .needsYou)
    let urgentReq = try #require(transport.requests.last)
    let urgentAPS = try apsDictionary(from: urgentReq)
    #expect(urgentReq.headers["apns-priority"] == "10" && urgentAPS["sound"] as? String == "default")
    #expect(urgentAPS["interruption-level"] as? String == "time-sensitive")
  }

  private func apsDictionary(from request: APNsRequest) throws -> [String: Any] {
    let json = try #require(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])
    return try #require(json["aps"] as? [String: Any])
  }

  @Test func notificationPreferencesPersistAsJsonObjectAndApplyLive() async throws {
    let directory = try makeTempDirectory()
    let home = try makeTempDirectory()
    try Data(#"{"pushEnabled": true}"#.utf8).write(to: directory.appending(path: "config.json"))
    let clock = TestClock()
    let transport = FakePushTransport()
    var config = HostConfig(port: 0, dataDirectory: directory, hostName: "Studio", pushEnabled: true, pushDone: true)
    config.pushPreview = false
    let runtime = try HostRuntime(
      config: config,
      pushClient: PushFixtures.client(transport, clock: clock),
      settingsEnvironment: HostSettingsService.Environment(home: home, executablePath: "/fake/tamok-host")
    )
    let settings = try #require(runtime.settings)

    let prefs = NotificationPreferences(
      tier: .needsYouOnly,
      approvalPriority: .active,
      donePriority: .silent,
      minimumDoneSeconds: 300,
      mutedSessionIds: ["zmx:s1"],
      mutedRepoPaths: ["/Users/example/dev/quiet"]
    )
    let encoded = try #require(prefs.encodedSettingValue())
    _ = try await settings.update([SettingChange(key: HostSettingKey.notificationPreferences, value: .string(encoded))])

    let snap = await settings.snapshot(deviceId: "d1")
    #expect(snap.notificationPreferences == prefs)
    #expect(snap.restartPending.isEmpty)

    // Stored as a clean nested JSON object in config.json and reloaded cleanly by HostConfig.load.
    let raw = try Data(contentsOf: directory.appending(path: "config.json"))
    let object = try #require(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
    #expect((object["notificationPreferences"] as? [String: Any])?["tier"] as? String == "needsYouOnly")
    let loaded = try HostConfig.load(environment: ["TAMOK_DATA_DIR": directory.path])
    #expect(loaded.notificationPreferences == prefs)
  }

  @Test func pinnedOnlyUsesSyncedClientPinsWithoutCustomInboxGroups() async throws {
    let ordinaryPinned = makeSession(id: "zmx:ordinary-pin", state: .working)
    let unpinnedInOldGroup = makeSession(id: "zmx:old-group-pin", state: .working)
    let syncedPrefs = NotificationPreferences(
      tier: .pinnedOnly,
      pinnedSessionIds: ["zmx:ordinary-pin"]
    )

    // Even when InboxGroupStore has no entry (isPinned == false), the synced ordinary pin notifies.
    #expect(NotificationPolicyEvaluator.evaluate(
      event: .needsYou, session: ordinaryPinned, isPinned: false, preferences: syncedPrefs
    ) != nil)
    // A session unpinned on iOS stays suppressed even if stale groups.json still returns isPinned == true.
    #expect(NotificationPolicyEvaluator.evaluate(
      event: .needsYou, session: unpinnedInOldGroup, isPinned: true, preferences: syncedPrefs
    ) == nil)
    // An explicitly synced empty list suppresses everything under .pinnedOnly.
    let clearedPrefs = NotificationPreferences(tier: .pinnedOnly, pinnedSessionIds: [])
    #expect(NotificationPolicyEvaluator.evaluate(
      event: .needsYou, session: unpinnedInOldGroup, isPinned: true, preferences: clearedPrefs
    ) == nil)

    // End-to-end through PushNotifier with no custom inbox groups.
    let clock = TestClock()
    let (store, _) = try await PushFixtures.store()
    let transport = FakePushTransport()
    let notifier = PushNotifier(
      hostName: "studio",
      sender: PushSender(devices: store, client: PushFixtures.client(transport, clock: clock)),
      notificationPreferences: syncedPrefs,
      isPinned: { _ in false },
      now: { clock.now },
      log: { _ in }
    )
    await notifier.handle(.snapshot(seq: 0, sessions: [ordinaryPinned, unpinnedInOldGroup]))
    let pinnedHit = await notifier.handle(
      .sessionUpdated(seq: 1, session: makeSession(id: "zmx:ordinary-pin", state: .needsYou(reason: .permission)))
    )
    let unpinnedHit = await notifier.handle(
      .sessionUpdated(seq: 2, session: makeSession(id: "zmx:old-group-pin", state: .needsYou(reason: .permission)))
    )
    #expect(pinnedHit == .needsYou && unpinnedHit == nil && transport.requests.count == 1)
  }
}
