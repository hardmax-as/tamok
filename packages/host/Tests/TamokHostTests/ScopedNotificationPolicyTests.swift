import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// Tests for hierarchical `session -> worktree -> repo -> global` notification rules and one-shot Done alerts.
@Suite(.timeLimit(.minutes(5)))
struct ScopedNotificationPolicyTests {
  private func makeSession(
    id: String,
    state: SessionState,
    repoRoot: String? = nil,
    cwd: String? = nil
  ) -> SessionSummary {
    SessionSummary(
      id: id,
      title: "Task",
      agent: "claude",
      source: "rosta",
      cwd: cwd,
      state: state,
      statusSource: .hook,
      updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
      repoRoot: repoRoot,
      capabilities: [.sendText]
    )
  }

  @Test func hierarchicalScopeRulesOverrideGlobalDefaultsAndPrecedence() {
    let repo = "/Users/example/dev/tamok"
    let worktreeA = "/Users/example/.supacode/repos/tamok/feat-a"
    let worktreeB = "/Users/example/.supacode/repos/tamok/feat-b"
    let sessionA = makeSession(id: "keeper_r-aaaaaaaa", state: .working, repoRoot: repo, cwd: worktreeA)
    let sessionB = makeSession(id: "keeper_r-bbbbbbbb", state: .working, repoRoot: repo, cwd: worktreeB)

    let prefs = NotificationPreferences(
      tier: .needsYouOnly,
      donePriority: .silent,
      repoRules: [repo: .all],
      worktreeRules: [worktreeA: .needsYouOnly, worktreeB: .muted],
      sessionRules: ["r-aaaaaaaa": .all]
    )

    let donePolicyA = NotificationPolicyEvaluator.doneTransitionPolicy(
      for: sessionA, pushDone: false, preferences: prefs
    )
    #expect(donePolicyA.enabled && !donePolicyA.consumesOneShot)
    let evalDoneA = NotificationPolicyEvaluator.evaluate(
      event: .done(workedFor: 30), session: sessionA, isPinned: false, preferences: prefs
    )
    #expect(evalDoneA?.interruptionLevel == "active" && evalDoneA?.sound == "default")

    #expect(NotificationPolicyEvaluator.evaluate(
      event: .needsYou, session: sessionB, isPinned: true, preferences: prefs
    ) == nil)
    #expect(!NotificationPolicyEvaluator.doneTransitionPolicy(
      for: sessionB, pushDone: true, preferences: prefs
    ).enabled)

    let sessionC = makeSession(
      id: "keeper_r-cccccccc", state: .working, repoRoot: repo, cwd: "/Users/example/.supacode/repos/tamok/feat-c"
    )
    #expect(NotificationPolicyEvaluator.doneTransitionPolicy(
      for: sessionC, pushDone: false, preferences: prefs
    ).enabled)
    #expect(NotificationPolicyEvaluator.evaluate(
      event: .done(workedFor: 15), session: sessionC, isPinned: false, preferences: prefs
    )?.interruptionLevel == "active")
  }

  @Test func oneShotPingOnceWhenDoneFiresEvenWhenMutedAndAutoDisarms() async throws {
    actor ConsumedRecorder {
      var ids: [String] = []
      func append(_ id: String) {
        ids.append(id)
      }
    }
    let clock = TestClock()
    let (store, _) = try await PushFixtures.store()
    let transport = FakePushTransport()
    let repo = "/Users/example/dev/quiet"
    let consumed = ConsumedRecorder()
    let prefs = NotificationPreferences(
      tier: .needsYouOnly,
      donePriority: .silent,
      minimumDoneSeconds: 300,
      repoRules: [repo: .muted],
      notifyOnceDoneSessionIds: ["r-oneshot1"]
    )
    let notifier = PushNotifier(
      hostName: "studio",
      sender: PushSender(devices: store, client: PushFixtures.client(transport, clock: clock)),
      pushDone: false,
      pushPreview: false,
      notificationPreferences: prefs,
      onConsumeOneShotDone: { sessionID in await consumed.append(sessionID) },
      now: { clock.now },
      log: { _ in }
    )
    let session = makeSession(id: "keeper_r-oneshot1", state: .working, repoRoot: repo, cwd: repo)
    await notifier.handle(.snapshot(seq: 0, sessions: [session]))

    clock.advance(2)
    let firstDone = await notifier.handle(
      .sessionUpdated(seq: 1, session: makeSession(id: "keeper_r-oneshot1", state: .idle, repoRoot: repo, cwd: repo))
    )
    #expect(firstDone == .done)
    #expect(transport.requests.count == 1)
    #expect(await consumed.ids == ["keeper_r-oneshot1"])

    clock.advance(650)
    _ = await notifier.handle(
      .sessionUpdated(seq: 2, session: makeSession(id: "keeper_r-oneshot1", state: .working, repoRoot: repo, cwd: repo))
    )
    clock.advance(400)
    let secondDone = await notifier.handle(
      .sessionUpdated(seq: 3, session: makeSession(id: "keeper_r-oneshot1", state: .idle, repoRoot: repo, cwd: repo))
    )
    #expect(secondDone == nil)
    #expect(transport.requests.count == 1)
  }
}
