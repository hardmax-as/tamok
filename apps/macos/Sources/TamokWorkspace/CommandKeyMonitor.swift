import AppKit
import Observation

/// Pure state transitions for holding Command to reveal `⌘1`–`⌘9` tab shortcut hints (`TAM-268`).
struct CommandModifierState: Equatable {
  private(set) var isCommandHeld = false

  /// True only when Command is held without Control or Option (matching `⌘1`–`⌘9` tab shortcuts).
  static func isCommandOnly(_ flags: NSEvent.ModifierFlags) -> Bool {
    let relevant = flags.intersection([.command, .control, .option])
    return relevant == .command
  }

  mutating func update(flags: NSEvent.ModifierFlags) {
    isCommandHeld = Self.isCommandOnly(flags)
  }

  mutating func reset() {
    isCommandHeld = false
  }

  static func showsShortcutHint(commandHeld: Bool, showsClose: Bool, hasNumber: Bool) -> Bool {
    hasNumber && commandHeld && !showsClose
  }
}

/// Lightweight local modifier monitor that tracks Command hold and resets on resign-active/resign-key (`TAM-268`).
@Observable
final class CommandKeyMonitor {
  private var state = CommandModifierState()
  private(set) var isCommandHeld = false
  private var eventMonitor: Any?
  private var observers: [NSObjectProtocol] = []

  func start() {
    guard eventMonitor == nil else { return }
    apply(flags: NSEvent.modifierFlags)
    eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
      self?.apply(flags: event.modifierFlags)
      return event
    }
    let center = NotificationCenter.default
    let resignNames: [Notification.Name] = [
      NSApplication.didResignActiveNotification,
      NSWindow.didResignKeyNotification,
    ]
    observers = resignNames.map { name in
      center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.reset() }
      }
    }
  }

  func stop() {
    if let eventMonitor {
      NSEvent.removeMonitor(eventMonitor)
      self.eventMonitor = nil
    }
    for observer in observers {
      NotificationCenter.default.removeObserver(observer)
    }
    observers.removeAll()
    reset()
  }

  func apply(flags: NSEvent.ModifierFlags) {
    state.update(flags: flags)
    if isCommandHeld != state.isCommandHeld {
      isCommandHeld = state.isCommandHeld
    }
  }

  func reset() {
    state.reset()
    if isCommandHeld {
      isCommandHeld = false
    }
  }

  deinit {
    MainActor.assumeIsolated {
      if let eventMonitor {
        NSEvent.removeMonitor(eventMonitor)
      }
      for observer in observers {
        NotificationCenter.default.removeObserver(observer)
      }
    }
  }
}
