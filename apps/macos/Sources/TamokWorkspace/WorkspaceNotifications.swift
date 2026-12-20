import AppKit
import Observation
import SwiftUI
import TamokClient
import TamokProtocol
import UserNotifications

/// One session or tab Workspace watches for attention: its key, state, and optional checkout/repo paths
/// so per-repo and per-worktree notification overrides resolve consistently with `tamok-host`.
struct AttentionSubject: Equatable {
  var key: HostSessionKey
  var state: SessionState?
  var worktreePath: String?
  var repoPath: String?

  init(
    key: HostSessionKey,
    state: SessionState?,
    worktreePath: String? = nil,
    repoPath: String? = nil
  ) {
    self.key = key
    self.state = state
    self.worktreePath = worktreePath
    self.repoPath = repoPath
  }
}

/// What the watch reads once a second.
struct AttentionSample {
  var subjects: [AttentionSubject]
  var focused: HostSessionKey?
  /// Whether Workspace is the active app.
  var active: Bool
}

/// One desktop notification, before it reaches `UNUserNotificationCenter`.
struct WorkspaceDesktopNotification: Equatable {
  nonisolated static let keyInfo = "tamokKey"

  var identifier: String
  var event: WorkspaceNotificationEvent
  var title: String
  var body: String
  var key: HostSessionKey
  var sound: WorkspaceNotificationSound
}

/// The notification calls Workspace makes, so tests never touch `UNUserNotificationCenter`: it raises an
/// Objective-C exception in a SwiftPM test binary, which is not an app bundle.
protocol UserNotificationClient: AnyObject {
  /// Called with a notification's key when the user clicks it.
  var onOpen: ((HostSessionKey) -> Void)? { get set }
  func requestAuthorization()
  func post(_ notification: WorkspaceDesktopNotification)
  func removeDelivered(identifiers: [String])
}

/// The real center, only inside an app bundle (`Tamok Workspace.app`).
final class LiveUserNotificationClient: NSObject, UserNotificationClient, UNUserNotificationCenterDelegate {
  var onOpen: ((HostSessionKey) -> Void)?
  private let center: UNUserNotificationCenter

  static var isAvailable: Bool {
    Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
  }

  /// Nil outside an app bundle (`swift test`, `swift run`).
  static func makeIfAvailable() -> LiveUserNotificationClient? {
    isAvailable ? LiveUserNotificationClient(center: .current()) : nil
  }

  private init(center: UNUserNotificationCenter) {
    self.center = center
    super.init()
    center.delegate = self
  }

  func requestAuthorization() {
    let center = center
    Task {
      _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
    }
  }

  func post(_ notification: WorkspaceDesktopNotification) {
    let content = UNMutableNotificationContent()
    content.title = notification.title
    content.body = notification.body
    content.threadIdentifier = "tamok.workspace." + notification.event.rawValue
    content.userInfo = [WorkspaceDesktopNotification.keyInfo: notification.key.text]
    content.sound = notification.sound == .system ? .default : nil
    if let name = notification.sound.systemSoundName {
      NSSound(named: NSSound.Name(name))?.play()
    }
    let request = UNNotificationRequest(identifier: notification.identifier, content: content, trigger: nil)
    center.add(request) { _ in }
  }

  func removeDelivered(identifiers: [String]) {
    guard !identifiers.isEmpty else { return }
    center.removeDeliveredNotifications(withIdentifiers: identifiers)
  }

  nonisolated func userNotificationCenter(
    _: UNUserNotificationCenter,
    willPresent _: UNNotification
  ) async -> UNNotificationPresentationOptions {
    // Posted while active only when the user turned off "only when inactive".
    [.banner, .list]
  }

  nonisolated func userNotificationCenter(
    _: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse
  ) async {
    guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
          let text = response.notification.request.content.userInfo[WorkspaceDesktopNotification.keyInfo] as? String,
          let key = HostSessionKey(text)
    else { return }
    await open(key)
  }

  private func open(_ key: HostSessionKey) {
    onOpen?(key)
  }
}

/// Watches every tab and session for transitions and turns them into desktop notifications, the Dock badge and
/// unread marks. It only alerts and focuses: it never types into, approves or closes a session.
@Observable
final class WorkspaceNotifications {
  let settings: WorkspaceNotificationSettings
  @ObservationIgnored let client: (any UserNotificationClient)?
  @ObservationIgnored private var tracker = WorkspaceAttentionTracker()
  @ObservationIgnored private var lastActiveFocus: HostSessionKey?
  @ObservationIgnored private var loop: Task<Void, Never>?
  @ObservationIgnored private let setBadge: (String?) -> Void
  /// The label last given to the Dock (nil: none).
  private(set) var badge: String?
  /// Keys that need the user now (for the sidebar's hoist and the badge).
  private(set) var needsYou: Set<HostSessionKey> = []
  @ObservationIgnored private var present: Set<HostSessionKey> = []
  @ObservationIgnored private var contexts: [HostSessionKey: (worktreePath: String?, repoPath: String?)] = [:]
  @ObservationIgnored private var lastSyncedHostPreferences: NotificationPreferences?
  /// Turns a key into the notification's wording; Workspace supplies titles only when a notification is posted.
  @ObservationIgnored var describe: (HostSessionKey) -> (agent: String, title: String) = { _ in ("Agent", "") }
  /// Brings Workspace forward on the key's repository, worktree and tab.
  @ObservationIgnored var focus: (HostSessionKey) -> Void = { _ in }
  /// Called whenever the user changes a repo/worktree/tab rule or one-shot Done ping so Workspace syncs `tamok-host`.
  @ObservationIgnored var onRulesChanged: ((WorkspaceNotificationSettings) -> Void)?

  init(
    settings: WorkspaceNotificationSettings,
    client: (any UserNotificationClient)?,
    setBadge: @escaping (String?) -> Void = { NSApp?.dockTile.badgeLabel = $0 }
  ) {
    self.settings = settings
    self.client = client
    self.setBadge = setBadge
    client?.onOpen = { [weak self] key in self?.open(key) }
  }

  static func identifier(for key: HostSessionKey) -> String {
    "tamok.attention." + key.text
  }

  /// Starts the once-a-second watch.
  func start(sample: @escaping () -> AttentionSample) {
    guard loop == nil else { return }
    if settings.enabled {
      client?.requestAuthorization()
    }
    loop = Task { [weak self] in
      while !Task.isCancelled {
        guard let self else { return }
        let now = sample()
        tick(subjects: now.subjects, focused: now.focused, active: now.active)
        try? await Task.sleep(for: .seconds(1))
      }
    }
  }

  func stop() {
    loop?.cancel()
    loop = nil
  }

  /// One observation of every subject.
  func tick(subjects: [AttentionSubject], focused: HostSessionKey?, active: Bool, now: Date = Date()) {
    contexts = Dictionary(
      subjects.map { ($0.key, ($0.worktreePath, $0.repoPath)) },
      uniquingKeysWith: { first, _ in first }
    )
    let armedKeys = Set(settings.notifyOnceDone.compactMap(HostSessionKey.init))
    let changes = tracker.observe(subjects, at: now, notifyOnceKeys: armedKeys)
    let activeFocus = active ? focused : nil
    if activeFocus != lastActiveFocus, let key = activeFocus {
      // Looking at a tab reads it and takes its notification off the screen.
      settings.setUnread(false, for: key)
      client?.removeDelivered(identifiers: [Self.identifier(for: key)])
    }
    lastActiveFocus = activeFocus
    client?.removeDelivered(identifiers: changes.resolved.map(Self.identifier))
    for event in changes.events {
      handle(event, focused: focused, active: active)
    }
    present = Set(subjects.map(\.key))
    let waiting = Set(subjects.filter { $0.state?.isNeedsYouState == true }.map(\.key))
    if waiting != needsYou {
      needsYou = waiting
    }
    updateBadge()
  }

  private func handle(_ event: AttentionEvent, focused: HostSessionKey?, active: Bool) {
    let context = contexts[event.key]
    let oneShotDone = event.kind == .done && settings.isNotifyOnceDone(event.key)
    let effective = settings.effectiveMode(
      for: event.key,
      worktreePath: context?.worktreePath,
      repoPath: context?.repoPath
    )
    if oneShotDone {
      settings.setNotifyOnceDone(false, for: event.key)
      onRulesChanged?(settings)
    }
    guard !(active && focused == event.key), shouldTrackAttention(
      event: event.kind,
      oneShotDone: oneShotDone,
      effective: effective
    ) else { return }
    if event.kind != .needsYou {
      settings.setUnread(true, for: event.key)
    }
    guard allowsDesktopBanner(event: event.kind, oneShotDone: oneShotDone, effective: effective),
          !(settings.onlyWhenInactive && active)
    else { return }
    let wording = describe(event.key)
    client?.post(WorkspaceDesktopNotification(
      identifier: Self.identifier(for: event.key),
      event: event.kind,
      title: event.kind.headline(agent: wording.agent),
      body: wording.title,
      key: event.key,
      sound: settings.sound(for: event.kind)
    ))
  }

  private func shouldTrackAttention(
    event: WorkspaceNotificationEvent,
    oneShotDone: Bool,
    effective: NotificationScopeMode?
  ) -> Bool {
    if oneShotDone {
      return true
    }
    switch effective {
    case .muted: return false
    case .needsYouOnly: return event != .done
    case .all, nil: return true
    }
  }

  private func allowsDesktopBanner(
    event: WorkspaceNotificationEvent,
    oneShotDone: Bool,
    effective: NotificationScopeMode?
  ) -> Bool {
    guard settings.enabled else { return false }
    if oneShotDone {
      return true
    }
    return switch effective {
    case .all: true
    case .needsYouOnly: event != .done && settings.isEnabled(event)
    case .muted: false
    case nil: settings.isEnabled(event)
    }
  }

  /// True when `key` is muted explicitly or via its enclosing worktree/repo.
  func isEffectivelyMuted(_ key: HostSessionKey) -> Bool {
    let context = contexts[key]
    return settings.effectiveMode(
      for: key,
      worktreePath: context?.worktreePath,
      repoPath: context?.repoPath
    ) == .muted
  }

  /// Needs-you sessions plus unread tabs, without muted ones; nil at zero or when the badge is off.
  var badgeCount: Int {
    let unread = settings.unread.compactMap(HostSessionKey.init).filter(present.contains)
    return needsYou.union(unread).count { !isEffectivelyMuted($0) }
  }

  func updateBadge() {
    let count = settings.dockBadge ? badgeCount : 0
    let label = count > 0 ? String(count) : nil
    if label != badge {
      badge = label
      setBadge(label)
    }
  }

  func open(_ key: HostSessionKey) {
    focus(key)
  }

  // MARK: - Repo, worktree, and tab menu actions (an explicit user action each)

  func toggleMute(_ key: HostSessionKey) {
    let muting = !settings.isMuted(key)
    setSessionRule(muting ? .muted : nil, for: key)
  }

  func setSessionRule(_ mode: NotificationScopeMode?, for key: HostSessionKey) {
    settings.setSessionRule(mode, for: key)
    if mode == .muted {
      client?.removeDelivered(identifiers: [Self.identifier(for: key)])
    }
    updateBadge()
    onRulesChanged?(settings)
  }

  func toggleNotifyOnceDone(_ key: HostSessionKey) {
    settings.setNotifyOnceDone(!settings.isNotifyOnceDone(key), for: key)
    onRulesChanged?(settings)
  }

  func setWorktreeRule(_ mode: NotificationScopeMode?, for worktreePath: String) {
    settings.setWorktreeRule(mode, for: worktreePath)
    updateBadge()
    onRulesChanged?(settings)
  }

  func setRepoRule(_ mode: NotificationScopeMode?, for repoPath: String) {
    settings.setRepoRule(mode, for: repoPath)
    updateBadge()
    onRulesChanged?(settings)
  }

  func clearAllScopedRules() {
    settings.clearScopedRules()
    updateBadge()
    onRulesChanged?(settings)
  }

  func recordSyncedHostPreferences(_ preferences: NotificationPreferences) {
    lastSyncedHostPreferences = preferences.sanitized()
  }

  func shouldPullHostPreferences(_ remote: NotificationPreferences) -> Bool {
    remote.sanitized() != lastSyncedHostPreferences
  }

  func toggleUnread(_ key: HostSessionKey) {
    settings.setUnread(!settings.isUnread(key), for: key)
    updateBadge()
  }
}
