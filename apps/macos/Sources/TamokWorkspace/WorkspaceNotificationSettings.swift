import Foundation
import Observation
import TamokClient
import TamokProtocol

/// The three moments Workspace may tell the user about on the desktop.
enum WorkspaceNotificationEvent: String, CaseIterable, Identifiable, Sendable {
  /// A session started waiting for the user: a permission, a question or input.
  case needsYou
  case failed
  /// Working → idle after at least `WorkspaceAttentionTracker.minimumWorkForDone` of work.
  case done

  var id: String {
    rawValue
  }

  var label: String {
    switch self {
    case .needsYou: "Needs you"
    case .failed: "Failed"
    case .done: "Done"
    }
  }

  /// "Claude needs you", "Codex failed", "Claude is done".
  func headline(agent: String) -> String {
    switch self {
    case .needsYou: "\(agent) needs you"
    case .failed: "\(agent) failed"
    case .done: "\(agent) is done"
    }
  }

  var defaultSound: WorkspaceNotificationSound {
    switch self {
    case .needsYou: .system
    case .failed: .basso
    case .done: .glass
    }
  }
}

/// A notification sound: macOS's default alert sound, one of the system sounds in `/System/Library/Sounds`, or none.
enum WorkspaceNotificationSound: String, CaseIterable, Identifiable, Sendable {
  case off, system
  case basso, blow, bottle, frog, funk, glass, hero, morse, ping, pop, purr, sosumi, submarine, tink

  var id: String {
    rawValue
  }

  var label: String {
    switch self {
    case .off: "None"
    case .system: "Default"
    default: systemSoundName ?? rawValue
    }
  }

  /// The `NSSound(named:)` name for a named system sound.
  var systemSoundName: String? {
    switch self {
    case .off, .system: nil
    default: rawValue.prefix(1).uppercased() + rawValue.dropFirst()
    }
  }
}

/// What the user chose under Settings → Notifications, kept per Mac in `UserDefaults` (nil: in memory only).
/// Muted, unread, and per-tab rules are kept by `HostSessionKey.text`, never by title; repo and worktree rules
/// are keyed by normalized checkout path and synced with the local `tamok-host` for iPhone push delivery.
@Observable
final class WorkspaceNotificationSettings {
  static let prefix = "workspace.notifications."
  static let maxKeys = 512

  @ObservationIgnored private let defaults: UserDefaults?

  var enabled: Bool {
    didSet { save(enabled, "enabled") }
  }

  var notifyNeedsYou: Bool {
    didSet { save(notifyNeedsYou, "needsYou") }
  }

  var notifyFailed: Bool {
    didSet { save(notifyFailed, "failed") }
  }

  var notifyDone: Bool {
    didSet { save(notifyDone, "done") }
  }

  /// Only while Workspace is not the active app, so the user is not told what they are looking at.
  var onlyWhenInactive: Bool {
    didSet { save(onlyWhenInactive, "onlyWhenInactive") }
  }

  var dockBadge: Bool {
    didSet { save(dockBadge, "dockBadge") }
  }

  /// Sidebar: worktrees with a session that needs the user move to the top of their repository.
  var hoistNeedsYou: Bool {
    didSet { save(hoistNeedsYou, "hoistNeedsYou") }
  }

  private(set) var sounds: [WorkspaceNotificationEvent: WorkspaceNotificationSound]
  private(set) var muted: [String]
  private(set) var unread: [String]
  var repoRules: [String: NotificationScopeMode]
  var worktreeRules: [String: NotificationScopeMode]
  var sessionRules: [String: NotificationScopeMode]
  private(set) var notifyOnceDone: [String]

  init(defaults: UserDefaults?) {
    self.defaults = defaults
    func flag(_ name: String, _ fallback: Bool) -> Bool {
      defaults?.object(forKey: Self.prefix + name) as? Bool ?? fallback
    }
    enabled = flag("enabled", true)
    notifyNeedsYou = flag("needsYou", true)
    notifyFailed = flag("failed", true)
    notifyDone = flag("done", true)
    onlyWhenInactive = flag("onlyWhenInactive", true)
    dockBadge = flag("dockBadge", true)
    hoistNeedsYou = flag("hoistNeedsYou", false)
    var sounds: [WorkspaceNotificationEvent: WorkspaceNotificationSound] = [:]
    for event in WorkspaceNotificationEvent.allCases {
      let saved = defaults?.string(forKey: Self.prefix + "sound." + event.rawValue)
      sounds[event] = saved.flatMap(WorkspaceNotificationSound.init(rawValue:)) ?? event.defaultSound
    }
    self.sounds = sounds
    muted = Self.keys(defaults?.stringArray(forKey: Self.prefix + "muted"))
    unread = Self.keys(defaults?.stringArray(forKey: Self.prefix + "unread"))
    repoRules = Self.loadRules(defaults, key: "repoRules", normalizePath: true)
    worktreeRules = Self.loadRules(defaults, key: "worktreeRules", normalizePath: true)
    sessionRules = Self.loadSessionRules(defaults)
    notifyOnceDone = Self.keys(defaults?.stringArray(forKey: Self.prefix + "notifyOnceDone"))
  }

  func isEnabled(_ event: WorkspaceNotificationEvent) -> Bool {
    guard enabled else { return false }
    return switch event {
    case .needsYou: notifyNeedsYou
    case .failed: notifyFailed
    case .done: notifyDone
    }
  }

  func sound(for event: WorkspaceNotificationEvent) -> WorkspaceNotificationSound {
    sounds[event] ?? event.defaultSound
  }

  func setSound(_ sound: WorkspaceNotificationSound, for event: WorkspaceNotificationEvent) {
    sounds[event] = sound
    defaults?.set(sound.rawValue, forKey: Self.prefix + "sound." + event.rawValue)
  }

  // MARK: - Per tab, worktree, and repo rules

  func isMuted(_ key: HostSessionKey?) -> Bool {
    guard let key else { return false }
    if let explicit = sessionRules[key.text] {
      return explicit == .muted
    }
    return muted.contains(key.text)
  }

  func setMuted(_ value: Bool, for key: HostSessionKey) {
    muted = Self.updating(muted, key.text, present: value)
    defaults?.set(muted, forKey: Self.prefix + "muted")
    if value {
      sessionRules[key.text] = .muted
    } else if sessionRules[key.text] == .muted {
      sessionRules.removeValue(forKey: key.text)
    }
    saveRules(sessionRules, key: "sessionRules")
  }

  func isUnread(_ key: HostSessionKey?) -> Bool {
    key.map { unread.contains($0.text) } ?? false
  }

  func setUnread(_ value: Bool, for key: HostSessionKey) {
    guard unread.contains(key.text) != value else { return }
    unread = Self.updating(unread, key.text, present: value)
    defaults?.set(unread, forKey: Self.prefix + "unread")
  }

  func setMutedList(_ list: [String]) {
    muted = list
    defaults?.set(muted, forKey: Self.prefix + "muted")
  }

  func setNotifyOnceDoneList(_ list: [String]) {
    notifyOnceDone = list
    defaults?.set(notifyOnceDone, forKey: Self.prefix + "notifyOnceDone")
  }

  func saveRules(_ rules: [String: NotificationScopeMode], key: String) {
    defaults?.set(rules.mapValues(\.rawValue), forKey: Self.prefix + key)
  }

  func resetDefaults() {
    enabled = true
    notifyNeedsYou = true
    notifyFailed = true
    notifyDone = true
    onlyWhenInactive = true
    dockBadge = true
    hoistNeedsYou = false
    for event in WorkspaceNotificationEvent.allCases {
      setSound(event.defaultSound, for: event)
    }
  }

  private func save(_ value: Bool, _ name: String) {
    defaults?.set(value, forKey: Self.prefix + name)
  }

  private static func loadRules(
    _ defaults: UserDefaults?,
    key: String,
    normalizePath: Bool
  ) -> [String: NotificationScopeMode] {
    guard let saved = defaults?.dictionary(forKey: prefix + key) as? [String: String] else { return [:] }
    var result: [String: NotificationScopeMode] = [:]
    for (rawKey, rawValue) in saved {
      guard let mode = NotificationScopeMode(rawValue: rawValue) else { continue }
      let cleaned = normalizePath ? NotificationPreferences.normalizedRepoPath(rawKey) : rawKey
      guard !cleaned.isEmpty, cleaned.utf8.count <= 1024 else { continue }
      result[cleaned] = mode
      if result.count == maxKeys {
        break
      }
    }
    return result
  }

  private static func loadSessionRules(_ defaults: UserDefaults?) -> [String: NotificationScopeMode] {
    let raw = loadRules(defaults, key: "sessionRules", normalizePath: false)
    return raw.filter { HostSessionKey($0.key) != nil }
  }

  /// Keeps the newest `maxKeys` well-formed keys.
  private static func keys(_ saved: [String]?) -> [String] {
    Array((saved ?? []).filter { HostSessionKey($0) != nil && $0.utf8.count <= 1024 }.suffix(maxKeys))
  }

  static func updating(_ list: [String], _ key: String, present: Bool) -> [String] {
    var next = list.filter { $0 != key }
    if present {
      next.append(key)
    }
    return Array(next.suffix(maxKeys))
  }
}
