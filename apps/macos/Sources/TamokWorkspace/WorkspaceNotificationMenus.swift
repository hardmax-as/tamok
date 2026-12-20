import SwiftUI
import TamokClient
import TamokProtocol

/// Reusable Notifications submenu for repository, folder, and worktree context menus.
struct WorkspaceScopeNotificationMenu: View {
  let title: String
  let inheritLabel: String
  let current: NotificationScopeMode?
  let onSelect: (NotificationScopeMode?) -> Void

  init(
    title: String = "Notifications",
    inheritLabel: String = "Inherit (Default)",
    current: NotificationScopeMode?,
    onSelect: @escaping (NotificationScopeMode?) -> Void
  ) {
    self.title = title
    self.inheritLabel = inheritLabel
    self.current = current
    self.onSelect = onSelect
  }

  var body: some View {
    Menu(title, systemImage: iconName) {
      Button {
        onSelect(nil)
      } label: {
        menuRow(inheritLabel, checked: current == nil)
      }
      Divider()
      Button {
        onSelect(.all)
      } label: {
        menuRow(NotificationScopeMode.all.title, checked: current == .all)
      }
      Button {
        onSelect(.needsYouOnly)
      } label: {
        menuRow(NotificationScopeMode.needsYouOnly.title, checked: current == .needsYouOnly)
      }
      Button {
        onSelect(.muted)
      } label: {
        menuRow(NotificationScopeMode.muted.title, checked: current == .muted)
      }
    }
  }

  private var iconName: String {
    switch current {
    case .all: "bell.badge.fill"
    case .needsYouOnly: "bell"
    case .muted: "bell.slash"
    case nil: "bell"
    }
  }

  @ViewBuilder
  private func menuRow(_ label: String, checked: Bool) -> some View {
    if checked {
      Label(label, systemImage: "checkmark")
    } else {
      Text(verbatim: label)
    }
  }

  /// Equivalent `AnchoredMenuEntry` submenu for AppKit `NSMenu` popups (`SidebarPlaceHeader`).
  static func anchoredEntry(
    inheritLabel: String = "Inherit (Default)",
    current: NotificationScopeMode?,
    onSelect: @escaping (NotificationScopeMode?) -> Void
  ) -> AnchoredMenuEntry {
    let icon = switch current {
    case .all: "bell.badge.fill"
    case .muted: "bell.slash"
    case .needsYouOnly, nil: "bell"
    }
    return .submenu(title: "Notifications", systemImage: icon, items: [
      .action(title: inheritLabel, checked: current == nil) { onSelect(nil) },
      .separator,
      .action(title: NotificationScopeMode.all.title, systemImage: "bell.badge", checked: current == .all) {
        onSelect(.all)
      },
      .action(title: NotificationScopeMode.needsYouOnly.title, systemImage: "bell", checked: current == .needsYouOnly) {
        onSelect(.needsYouOnly)
      },
      .action(title: NotificationScopeMode.muted.title, systemImage: "bell.slash", checked: current == .muted) {
        onSelect(.muted)
      },
    ])
  }
}

/// Subtle bell badge shown on a repository header or worktree row when an explicit notification rule is set.
struct WorkspaceScopeNotificationBadge: View {
  let mode: NotificationScopeMode?

  var body: some View {
    if let mode {
      switch mode {
      case .all:
        Image(systemName: "bell.badge.fill")
          .font(.system(size: 9.5, weight: .semibold))
          .foregroundStyle(Color.green.opacity(0.88))
          .help("Notifications: All alerts including When Done (Mac + iPhone)")
          .accessibilityLabel("Notifications set to All including Done")
      case .needsYouOnly:
        Image(systemName: "bell")
          .font(.system(size: 9.5, weight: .medium))
          .foregroundStyle(.secondary)
          .help("Notifications: Needs you only (Mac + iPhone)")
          .accessibilityLabel("Notifications set to Needs you only")
      case .muted:
        Image(systemName: "bell.slash")
          .font(.system(size: 9.5, weight: .medium))
          .foregroundStyle(.tertiary)
          .help("Notifications muted (Mac + iPhone)")
          .accessibilityLabel("Notifications muted")
      }
    }
  }
}

/// Ping Once When Done, scoped Notifications submenu, and Mark as Unread for one tab's context menu.
struct WorkspaceNotificationTabMenu: View {
  let notifications: WorkspaceNotifications?
  let key: HostSessionKey?

  var body: some View {
    if let notifications, let key {
      let settings = notifications.settings
      let armed = settings.isNotifyOnceDone(key)
      Button {
        notifications.toggleNotifyOnceDone(key)
      } label: {
        Label(
          armed ? "Cancel Ping When Done" : "Ping Once When Done",
          systemImage: armed ? "bell.badge.fill" : "bell.badge"
        )
      }
      WorkspaceScopeNotificationMenu(
        title: "Notifications",
        inheritLabel: "Inherit (from Worktree / Repo)",
        current: settings.explicitSessionRule(for: key)
      ) { mode in
        notifications.setSessionRule(mode, for: key)
      }
      Button(settings.isUnread(key) ? "Mark as Read" : "Mark as Unread") { notifications.toggleUnread(key) }
      Divider()
    }
  }
}

/// The small marks a tab shows next to its title: one-shot ping bell, custom alert override, mute, and unread dot.
struct WorkspaceNotificationTabMarks: View {
  let notifications: WorkspaceNotifications?
  let key: HostSessionKey?

  var body: some View {
    if let notifications, let key {
      let settings = notifications.settings
      if settings.isNotifyOnceDone(key) {
        Image(systemName: "bell.badge.fill")
          .font(.system(size: 9.5, weight: .semibold))
          .foregroundStyle(Color.green)
          .help("Armed: notify once when this agent finishes (Mac + iPhone)")
          .accessibilityLabel("Ping once when done armed")
      } else if notifications.isEffectivelyMuted(key) {
        Image(systemName: "bell.slash")
          .font(.system(size: 9, weight: .medium))
          .foregroundStyle(.tertiary)
          .help("Notifications muted")
          .accessibilityLabel("Notifications muted")
      } else if settings.explicitSessionRule(for: key) == .all {
        Image(systemName: "bell.fill")
          .font(.system(size: 9, weight: .medium))
          .foregroundStyle(Color.green.opacity(0.85))
          .help("Notifications: All alerts including When Done")
          .accessibilityLabel("Notifications set to All including Done")
      }
      if settings.isUnread(key) {
        Circle()
          .fill(WorkspaceChrome.selection)
          .frame(width: 6, height: 6)
          .help("Unread")
          .accessibilityLabel("Unread")
      }
    }
  }
}
