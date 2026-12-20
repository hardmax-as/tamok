import AppIntents

struct InboxShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: WhatNeedsMeIntent(),
      phrases: ["What needs me in \(.applicationName)?"],
      shortTitle: "What needs me?",
      systemImageName: "tray"
    )
    AppShortcut(
      intent: OpenInboxSessionIntent(),
      phrases: ["Open \(\.$target) in \(.applicationName)"],
      shortTitle: "Open session",
      systemImageName: "terminal"
    )
  }
}
