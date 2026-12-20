import Foundation
import TamokProtocol

/// A source whose sessions a terminal on this Mac can attach to with the multiplexer's own client (`tamok attach`).
protocol TerminalAttachSource: SessionSource {
  /// The program and arguments that attach to the raw session `sessionID`, or nil when it cannot be attached.
  func attachCommand(sessionID: String) async -> [String]?
}

extension SessionRegistry {
  /// How `tamok attach` reaches a session; nil for sources without their own attach client.
  func attachCommand(sessionID: String) async -> [String]? {
    guard let route = routes[sessionID], let source = route.source as? any TerminalAttachSource else { return nil }
    return await source.attachCommand(sessionID: route.rawID)
  }
}

/// tmux attaches with its own client after making the pane current in its window and session. That also moves any
/// other client of that tmux session to the pane.
extension TmuxSource: TerminalAttachSource {
  func attachCommand(sessionID: String) -> [String]? {
    guard let record = records[sessionID] else { return nil }
    let pane = record.pane.paneId
    return [
      configuration.tmuxPath, "-S", record.socket,
      "select-window", "-t", pane, ";", "select-pane", "-t", pane, ";", "attach-session", "-t", pane,
    ]
  }
}
