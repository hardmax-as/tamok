import Foundation
import TamokProtocol

/// The dropped-host state on demand: `dropAfter` after the first connect the demo Mac closes the
/// connection and refuses every reconnect, so UI tests and screenshots can show the connection pill's
/// dropped state with the last known rows still on screen (TAM-21).
extension DemoHost {
  func scheduleDrop() {
    guard let dropAfter, dropTask == nil else {
      return
    }
    dropTask = Task { [weak self] in
      try? await Task.sleep(for: dropAfter)
      await self?.drop()
    }
  }

  func drop() async {
    dropped = true
    earningsTask?.cancel()
    await queue?.close()
    queue = nil
  }
}

#if DEBUG
  public extension DemoHost {
    /// Lets the app's DEBUG-only UI test trigger the fixture drop after observing a live connection.
    func dropForTesting() async {
      await drop()
    }
  }
#endif
