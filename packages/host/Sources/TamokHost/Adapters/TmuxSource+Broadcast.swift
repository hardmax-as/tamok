import Foundation
import TamokProtocol

extension TmuxSource: TerminalBroadcastEvidence {
  func screenAllowsBroadcast(_ id: String) async -> Bool {
    guard let record = records[id], let screen = await plainScreen(record) else { return false }
    return TerminalBroadcastWriter.permitsInput(screen)
  }

  func broadcastRecipient(_ id: String) async -> TerminalBroadcastRecipient? {
    guard let record = records[id] else { return nil }
    let status = await configuration.programStatus?.summary(socket: record.socket, pane: record.pane.paneId)
    return .init(
      pid: record.match.agentPid,
      terminalPID: record.pane.pid,
      agent: record.match.agent,
      nativeID: record.enrichment?.agentSessionID,
      instance: nil,
      status: status?.broadcastStatus,
      current: configuration.broadcastProcess
    )
  }
}
