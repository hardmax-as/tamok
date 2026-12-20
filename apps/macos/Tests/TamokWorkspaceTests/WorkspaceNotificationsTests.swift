import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// Records what Workspace would hand to `UNUserNotificationCenter`.
final class FakeUserNotificationClient: UserNotificationClient {
  var onOpen: ((HostSessionKey) -> Void)?
  var authorizationRequests = 0
  var posted: [WorkspaceDesktopNotification] = []
  var removed: [String] = []

  func requestAuthorization() {
    authorizationRequests += 1
  }

  func post(_ notification: WorkspaceDesktopNotification) {
    posted.append(notification)
  }

  func removeDelivered(identifiers: [String]) {
    removed += identifiers
  }
}

@Suite(.serialized)
struct WorkspaceNotificationsTests {
  let first = HostSessionKey(hostId: "local", sessionId: "tab-1")
  let second = HostSessionKey(hostId: "ridge", sessionId: "zmx:session-2")
  let start = Date(timeIntervalSince1970: 1_800_000_000)

  final class Badge {
    var labels: [String?] = []
  }

  struct Harness {
    let notifications: WorkspaceNotifications
    let client: FakeUserNotificationClient
    let badge: Badge
  }

  func make() -> Harness {
    let client = FakeUserNotificationClient()
    let badge = Badge()
    let notifications = WorkspaceNotifications(
      settings: WorkspaceNotificationSettings(defaults: nil), client: client, setBadge: { badge.labels.append($0) }
    )
    notifications.describe = { key in ("Claude", "title of " + key.sessionId) }
    return Harness(notifications: notifications, client: client, badge: badge)
  }

  func subjects(_ first: SessionState?, _ second: SessionState? = .idle) -> [AttentionSubject] {
    [AttentionSubject(key: self.first, state: first), AttentionSubject(key: self.second, state: second)]
  }

  @Test func liveClientIsNeverCreatedOutsideAnAppBundle() {
    #expect(!LiveUserNotificationClient.isAvailable)
    #expect(LiveUserNotificationClient.makeIfAvailable() == nil)
  }

  @Test func trackerAlertsOnTransitionsOnlyAndReportsResolvedKeys() {
    var tracker = WorkspaceAttentionTracker()
    // First sight is a baseline: a session that already waits does not alert at launch.
    #expect(tracker.observe(subjects(.needsYou(reason: .permission)), at: start).events.isEmpty)
    var changes = tracker.observe(subjects(.working), at: start.addingTimeInterval(1))
    #expect(changes.events.isEmpty)
    #expect(changes.resolved == [first])
    changes = tracker.observe(subjects(.needsYou(reason: .question)), at: start.addingTimeInterval(2))
    #expect(changes.events == [AttentionEvent(key: first, kind: .needsYou)])
    // Still waiting, for another reason: no second alert.
    #expect(tracker.observe(subjects(.needsYou(reason: .input)), at: start.addingTimeInterval(3)).events.isEmpty)
    changes = tracker.observe(subjects(.needsYou(reason: .input), .failed), at: start.addingTimeInterval(4))
    #expect(changes.events == [AttentionEvent(key: second, kind: .failed)])
    // A subject that disappears while it waits is resolved too.
    changes = tracker.observe([AttentionSubject(key: first, state: .working)], at: start.addingTimeInterval(5))
    #expect(Set(changes.resolved) == [first, second])
  }

  @Test func doneNeedsTenSecondsOfWork() {
    var tracker = WorkspaceAttentionTracker()
    _ = tracker.observe(subjects(.idle), at: start)
    _ = tracker.observe(subjects(.working), at: start.addingTimeInterval(1))
    #expect(tracker.observe(subjects(.idle), at: start.addingTimeInterval(5)).events.isEmpty)
    _ = tracker.observe(subjects(.working), at: start.addingTimeInterval(6))
    _ = tracker.observe(subjects(.working), at: start.addingTimeInterval(12))
    // A local tab's progress report ends with no state at all.
    #expect(tracker.observe(subjects(nil), at: start.addingTimeInterval(17)).events
      == [AttentionEvent(key: first, kind: .done)])
  }

  @Test func notifiesInTheBackgroundAndClickFocusesTheExactTab() {
    let harness = make()
    let (notifications, client) = (harness.notifications, harness.client)
    var focused: [HostSessionKey] = []
    notifications.focus = { focused.append($0) }
    notifications.tick(subjects: subjects(.working), focused: nil, active: false, now: start)
    notifications.tick(subjects: subjects(.needsYou(reason: .permission)), focused: nil, active: false, now: start)
    let note = try? #require(client.posted.first)
    #expect(client.posted.count == 1)
    #expect(note?.title == "Claude needs you")
    #expect(note?.body == "title of tab-1")
    #expect(note?.identifier == WorkspaceNotifications.identifier(for: first))
    #expect(note?.sound == .system)
    client.onOpen?(first)
    #expect(focused == [first])
  }

  @Test func activeAppStaysQuietButMarksOtherTabsUnread() {
    let harness = make()
    let (notifications, client, badge) = (harness.notifications, harness.client, harness.badge)
    let now = start
    notifications.tick(subjects: subjects(.working, .working), focused: first, active: true, now: now)
    notifications.tick(
      subjects: subjects(.idle, .failed), focused: first, active: true, now: now.addingTimeInterval(20)
    )
    #expect(client.posted.isEmpty)
    // The focused tab is read; the other one failed and is unread.
    #expect(!notifications.settings.isUnread(first))
    #expect(notifications.settings.isUnread(second))
    #expect(badge.labels.last == "1")

    // With "only when inactive" off, an active app shows banners for other tabs.
    notifications.settings.onlyWhenInactive = false
    notifications.tick(
      subjects: subjects(.idle, .working), focused: first, active: true, now: now.addingTimeInterval(21)
    )
    notifications.tick(
      subjects: subjects(.idle, .needsYou(reason: .question)), focused: first, active: true,
      now: now.addingTimeInterval(22)
    )
    #expect(client.posted.map(\.key) == [second])
  }

  @Test func mutedTabsNeitherNotifyNorCount() {
    let harness = make()
    let (notifications, client, badge) = (harness.notifications, harness.client, harness.badge)
    notifications.toggleMute(first)
    #expect(client.removed == [WorkspaceNotifications.identifier(for: first)])
    notifications.tick(subjects: subjects(.working), focused: nil, active: false, now: start)
    notifications.tick(subjects: subjects(.needsYou(reason: .permission)), focused: nil, active: false, now: start)
    #expect(client.posted.isEmpty)
    #expect(notifications.badgeCount == 0)
    #expect(badge.labels.allSatisfy { $0 == nil })
    notifications.toggleMute(first)
    #expect(notifications.badgeCount == 1)
  }

  @Test func badgeCountsNeedsYouAndUnreadAndClearsToNil() {
    let harness = make()
    let (notifications, client, badge) = (harness.notifications, harness.client, harness.badge)
    notifications.tick(subjects: subjects(.working, .idle), focused: nil, active: false, now: start)
    notifications.tick(subjects: subjects(.needsYou(reason: .input), .idle), focused: nil, active: false, now: start)
    #expect(badge.labels.last == "1")
    notifications.toggleUnread(second)
    #expect(badge.labels.last == "2")
    // Answering the agent resolves it: its notification is taken back, and the badge drops.
    notifications.tick(subjects: subjects(.working, .idle), focused: nil, active: false, now: start)
    #expect(client.removed.contains(WorkspaceNotifications.identifier(for: first)))
    #expect(badge.labels.last == "1")
    // Looking at the unread tab reads it.
    notifications.tick(subjects: subjects(.working, .idle), focused: second, active: true, now: start)
    #expect(!notifications.settings.isUnread(second))
    #expect(badge.labels.last == .some(nil))
    notifications.settings.dockBadge = false
    notifications.toggleUnread(first)
    #expect(badge.labels.last == .some(nil))
  }

  @Test func markingTheFocusedTabUnreadLastsUntilTheUserComesBack() {
    let notifications = make().notifications
    notifications.tick(subjects: subjects(.idle), focused: first, active: true, now: start)
    notifications.toggleUnread(first)
    notifications.tick(subjects: subjects(.idle), focused: first, active: true, now: start)
    #expect(notifications.settings.isUnread(first))
    notifications.tick(subjects: subjects(.idle), focused: second, active: true, now: start)
    notifications.tick(subjects: subjects(.idle), focused: first, active: true, now: start)
    #expect(!notifications.settings.isUnread(first))
  }

  @Test func settingsPersistPerMac() throws {
    let suite = "local.tamok.test.notifications." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = WorkspaceNotificationSettings(defaults: defaults)
    #expect(settings.enabled && settings.onlyWhenInactive && settings.dockBadge && !settings.hoistNeedsYou)
    settings.notifyDone = false
    settings.hoistNeedsYou = true
    settings.setSound(.off, for: .needsYou)
    settings.setMuted(true, for: second)
    settings.setUnread(true, for: first)
    let reloaded = WorkspaceNotificationSettings(defaults: defaults)
    #expect(!reloaded.isEnabled(.done) && reloaded.isEnabled(.needsYou))
    #expect(reloaded.hoistNeedsYou)
    #expect(reloaded.sound(for: .needsYou) == .off)
    #expect(reloaded.isMuted(second) && reloaded.isUnread(first))
    reloaded.enabled = false
    #expect(!reloaded.isEnabled(.needsYou))
    reloaded.resetDefaults()
    #expect(reloaded.isEnabled(.done) && reloaded.sound(for: .needsYou) == .system)
  }

  @Test func startAsksForPermissionOnlyWhenEnabled() {
    let harness = make()
    let (notifications, client) = (harness.notifications, harness.client)
    notifications.settings.enabled = false
    notifications.start { AttentionSample(subjects: [], focused: nil, active: false) }
    notifications.stop()
    #expect(client.authorizationRequests == 0)
    notifications.settings.enabled = true
    notifications.start { AttentionSample(subjects: [], focused: nil, active: false) }
    notifications.stop()
    #expect(client.authorizationRequests == 1)
  }

  @Test func hoistMovesWaitingWorktreesFirstAndKeepsTheRestInOrder() {
    func row(_ path: String) -> WorktreeRow {
      WorktreeRow(path: path, branch: path, isDefault: false, title: path)
    }
    let groups = [
      WorktreeGroup(prefix: nil, rows: [row("main"), row("a"), row("b")]),
      WorktreeGroup(prefix: "feat", rows: [row("feat/x"), row("feat/y")]),
    ]
    let hoisted = Workspace.hoist(groups) { ["b", "feat/y"].contains($0.path) }
    #expect(hoisted.map { $0.rows.map(\.path) } == [["b", "main", "a"], ["feat/y", "feat/x"]])
    let one = Workspace.hoist(groups) { $0.path == "feat/y" }
    #expect(one.map(\.prefix) == ["feat", nil])
  }

  @Test func scopedRepoWorktreeTabRulesAndOneShotDoneWork() {
    let harness = make()
    let (notifications, client, badge) = (harness.notifications, harness.client, harness.badge)
    let repo = "/Users/example/dev/tamok"
    let wtA = "/Users/example/worktrees/tamok/feat-a"
    let wtB = "/Users/example/worktrees/tamok/feat-b"
    var syncedCount = 0
    notifications.onRulesChanged = { _ in syncedCount += 1 }

    notifications.settings.notifyDone = false
    notifications.setRepoRule(.all, for: repo)
    notifications.setWorktreeRule(.muted, for: wtB)
    #expect(syncedCount == 2)

    let initial = [
      AttentionSubject(key: first, state: .working, worktreePath: wtA, repoPath: repo),
      AttentionSubject(key: second, state: .working, worktreePath: wtB, repoPath: repo),
    ]
    notifications.tick(subjects: initial, focused: nil, active: false, now: start)

    let done = [
      AttentionSubject(key: first, state: .idle, worktreePath: wtA, repoPath: repo),
      AttentionSubject(key: second, state: .idle, worktreePath: wtB, repoPath: repo),
    ]
    notifications.tick(subjects: done, focused: nil, active: false, now: start.addingTimeInterval(15))
    #expect(client.posted.map(\.key) == [first] && client.posted.first?.event == .done)
    #expect(badge.labels.last == "1")

    notifications.toggleNotifyOnceDone(second)
    let workingAgain = [
      AttentionSubject(key: first, state: .idle, worktreePath: wtA, repoPath: repo),
      AttentionSubject(key: second, state: .working, worktreePath: wtB, repoPath: repo),
    ]
    notifications.tick(subjects: workingAgain, focused: nil, active: false, now: start.addingTimeInterval(20))
    notifications.tick(subjects: done, focused: nil, active: false, now: start.addingTimeInterval(22))
    #expect(client.posted.count == 2 && client.posted.last?.key == second)
    #expect(!notifications.settings.isNotifyOnceDone(second))
  }

  @Test func scopedRulesProjectAndReverseSyncWithHostPreferences() {
    let notifications = make().notifications
    let repo = "/Users/example/dev/tamok"
    let wtB = "/Users/example/worktrees/tamok/feat-b"
    notifications.setRepoRule(.all, for: repo)
    notifications.setWorktreeRule(.muted, for: wtB)
    notifications.setSessionRule(.all, for: first)
    notifications.toggleNotifyOnceDone(second)

    let projected = notifications.settings.mergingIntoHostPreferences(.default) { key in
      "keeper_" + key.sessionId
    }
    #expect(projected.repoRules == [repo: .all])
    #expect(projected.worktreeRules == [wtB: .muted])
    #expect(projected.sessionRules == ["keeper_tab-1": .all])
    #expect(projected.notifyOnceDoneSessionIds == ["keeper_\(second.sessionId)"])

    let fresh = WorkspaceNotificationSettings(defaults: nil)
    fresh.applyingHostPreferences(projected) { sid in
      let raw = sid.replacingOccurrences(of: "keeper_", with: "")
      return raw == first.sessionId ? first : second
    }
    #expect(fresh.explicitRepoRule(for: repo) == .all)
    #expect(fresh.explicitWorktreeRule(for: wtB) == .muted)
    #expect(fresh.explicitSessionRule(for: first) == .all)
    #expect(fresh.isNotifyOnceDone(second))
  }
}
