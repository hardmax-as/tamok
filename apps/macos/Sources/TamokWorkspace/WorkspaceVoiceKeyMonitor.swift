import AppKit
import SwiftUI

/// In-window keyboard trigger monitor: installed ONLY while `settings.enabled == true`.
/// Supports collision-free Right ⌥ hold/double-tap, ⌃⌥Space, ⌘⇧V, plus Esc/any-key cancel during countdown.
final class WorkspaceVoiceKeyMonitor {
  private weak var voice: WorkspaceVoiceController?
  private var monitor: Any?
  private var rightOptionDownAt: Date?
  private var lastRightOptionTapAt: Date?
  private var holdTask: Task<Void, Never>?
  private var holdTriggered = false

  init(voice: WorkspaceVoiceController) {
    self.voice = voice
  }

  func sync() {
    guard let voice, voice.settings.enabled else {
      stop()
      return
    }
    guard monitor == nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
      guard let self else { return event }
      return handle(event)
    }
  }

  func stop() {
    holdTask?.cancel()
    holdTask = nil
    if let monitor {
      NSEvent.removeMonitor(monitor)
      self.monitor = nil
    }
  }

  private func handle(_ event: NSEvent) -> NSEvent? {
    guard let voice, voice.settings.enabled else { return event }
    if event.type == .keyDown {
      if voice.phase == .countdown {
        voice.cancelCountdown()
        return nil
      }
      if event.keyCode == 53, voice.isDictating {
        voice.cancel()
        return nil
      }
      if voice.isDictating, event.keyCode == 36, event.modifierFlags.contains(.command) {
        voice.stopAndSend()
        return nil
      }
      return handleShortcutKeyDown(event, voice: voice)
    }
    if event.type == .flagsChanged, voice.settings.shortcut == .rightOptionHold {
      handleRightOption(event, voice: voice)
    }
    return event
  }

  private func handleShortcutKeyDown(_ event: NSEvent, voice: WorkspaceVoiceController) -> NSEvent? {
    let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
    switch voice.settings.shortcut {
    case .controlOptionSpace:
      if event.keyCode == 49, mods == [.control, .option] {
        voice.toggleDictation()
        return nil
      }
    case .commandShiftV:
      if event.charactersIgnoringModifiers?.lowercased() == "v", mods == [.command, .shift] {
        voice.toggleDictation()
        return nil
      }
    case .none, .rightOptionHold:
      break
    }
    return event
  }

  private func handleRightOption(_ event: NSEvent, voice: WorkspaceVoiceController) {
    // macOS Right Option hardware keyCode is 61 (leaves Left Option 58 completely untouched for Nordic @{}[]|$).
    guard event.keyCode == 61 else { return }
    let pressed = event.modifierFlags.contains(.option)
    if pressed {
      rightOptionDownAt = Date()
      holdTriggered = false
      holdTask?.cancel()
      holdTask = Task { [weak self] in
        do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
        guard let self, rightOptionDownAt != nil else { return }
        holdTriggered = true
        if voice.phase == .idle {
          voice.startDictation()
        }
      }
    } else {
      holdTask?.cancel()
      holdTask = nil
      let wasHold = holdTriggered
      rightOptionDownAt = nil
      holdTriggered = false
      if wasHold {
        if voice.phase == .listening {
          voice.stopAndInsert()
        }
      } else {
        let now = Date()
        if let prev = lastRightOptionTapAt, now.timeIntervalSince(prev) <= 0.35 {
          lastRightOptionTapAt = nil
          voice.toggleDictation()
        } else {
          lastRightOptionTapAt = now
        }
      }
    }
  }
}

/// Connects `WorkspaceVoiceKeyMonitor` and reply watching to the Workspace window lifecycle.
struct WorkspaceVoiceLifecycleModifier: ViewModifier {
  let voice: WorkspaceVoiceController
  @State private var monitor: WorkspaceVoiceKeyMonitor?

  func body(content: Content) -> some View {
    content
      .onAppear {
        let keyMonitor = monitor ?? WorkspaceVoiceKeyMonitor(voice: voice)
        monitor = keyMonitor
        keyMonitor.sync()
        voice.startReplyWatchIfNeeded()
      }
      .onChange(of: voice.settings.enabled) {
        monitor?.sync()
        if voice.settings.enabled {
          voice.startReplyWatchIfNeeded()
        } else {
          voice.cancel()
        }
      }
      .onChange(of: voice.settings.readAloud) {
        voice.startReplyWatchIfNeeded()
      }
      .onDisappear {
        monitor?.stop()
        voice.cancel()
      }
  }
}
