import SwiftUI
import TamokClient

nonisolated struct RemoteFocus: Equatable {
  let connection: HostConnection
  let liveID: UUID
  let sessionID: String

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.connection === rhs.connection && lhs.liveID == rhs.liveID && lhs.sessionID == rhs.sessionID
  }
}

extension Workspace {
  var focusedTerminal: RemoteFocus? {
    guard showingReaders, let key = selection, let host = host(key.hostId), host.enabled,
          let connection = host.connection, let liveID = host.store.liveID,
          let session = host.store.sessions[key.sessionId], session.keeperResume == nil,
          session.terminalInstance != nil || session.capabilities.contains(.readScreen) else { return nil }
    return RemoteFocus(connection: connection, liveID: liveID, sessionID: key.sessionId)
  }
}

/// Serializes reports when focus moves while a socket send is suspended.
final class WorkspaceFocus {
  private var wanted: RemoteFocus?
  private var reported: RemoteFocus?
  private var renewal = false
  private var sending = false

  func update(_ target: RemoteFocus?, active: Bool, keyWindow: Bool, renew: Bool = false) {
    wanted = active && keyWindow ? target : nil
    renewal = wanted != nil && (renewal || renew)
    guard !sending, wanted != reported || renewal else { return }
    sending = true
    Task {
      while wanted != reported || renewal {
        if let old = reported, old != wanted {
          reported = nil
          await old.connection.reportDesktopFocus(nil, liveID: old.liveID)
        } else if let target = wanted {
          reported = target
          renewal = false
          await target.connection.reportDesktopFocus(target.sessionID, liveID: target.liveID)
        }
      }
      sending = false
    }
  }
}

/// The anchor follows the workspace window even when the user switches away from the readers.
struct WorkspaceFocusView: View {
  let workspace: Workspace
  let readersVisible: Bool

  var body: some View {
    WindowFocusAnchor(target: readersVisible ? workspace.focusedTerminal : nil)
  }
}

private struct WindowFocusAnchor: NSViewRepresentable {
  let target: RemoteFocus?

  func makeNSView(context _: Context) -> Anchor {
    Anchor()
  }

  func updateNSView(_ view: Anchor, context _: Context) {
    view.target = target
    view.refresh()
  }

  static func dismantleNSView(_ view: Anchor, coordinator _: ()) {
    view.stop()
  }

  final class Anchor: NSView {
    var target: RemoteFocus?
    private let focus = WorkspaceFocus()
    private var timer: Task<Void, Never>?
    private var observed: [Notification.Name] = []

    private var isKeyReader: Bool {
      !observed.isEmpty && window?.isKeyWindow == true && window?.attachedSheet == nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      stop()
      super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard let window else { return }
      let windowChanges = [
        NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.didEndSheetNotification,
      ]
      for name in windowChanges {
        observe(name, on: window, selector: #selector(focusChanged(_:)))
      }
      for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
        observe(name, on: NSApp, selector: #selector(focusChanged(_:)))
      }
      observe(NSWindow.willBeginSheetNotification, on: window, selector: #selector(sheetOpening(_:)))
      observe(NSWindow.willCloseNotification, on: window, selector: #selector(closing(_:)))
      refresh()
    }

    private func observe(_ name: Notification.Name, on object: AnyObject, selector: Selector) {
      NotificationCenter.default.addObserver(self, selector: selector, name: name, object: object)
      observed.append(name)
    }

    @objc private func focusChanged(_: Notification) {
      refresh()
    }

    @objc private func closing(_: Notification) {
      stop()
    }

    @objc private func sheetOpening(_: Notification) {
      withdraw()
    }

    private func withdraw() {
      timer?.cancel()
      timer = nil
      focus.update(nil, active: false, keyWindow: false)
    }

    func stop() {
      for name in observed {
        NotificationCenter.default.removeObserver(self, name: name, object: nil)
      }
      observed.removeAll()
      withdraw()
    }

    func refresh() {
      let active = NSApp.isActive
      let key = isKeyReader
      focus.update(target, active: active, keyWindow: key)
      guard active, key, target != nil else {
        timer?.cancel()
        timer = nil
        return
      }
      guard timer == nil else { return }
      timer = Task { [weak self] in
        while !Task.isCancelled {
          do { try await Task.sleep(for: .seconds(10)) } catch { return }
          guard let self else { return }
          focus.update(target, active: NSApp.isActive, keyWindow: isKeyReader, renew: true)
        }
      }
    }
  }
}
