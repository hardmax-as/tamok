import Foundation
import TamokProtocol

extension KeeperSource {
  /// Bytes from a client's keys sheet, paste or Stop (TAM-144). They go through the keeper's exclusive keyboard grant
  /// for the shell instance the client showed, the grant the Mac's interactive terminal uses. This throws when that
  /// shell is gone or another pane holds the grant. The host checked the device before calling.
  func type(_ text: String, submit: Bool, sessionID: String, instance: UUID) async throws {
    let terminal = try await attach(sessionID, instance: instance)
    defer { try? (terminal as? KeeperInteractive)?.handle.close() }
    let bytes = Data(text.utf8)
    var wrote = false
    do {
      for offset in stride(from: 0, to: bytes.count, by: TerminalTurn.inputLimit) {
        let chunk = bytes.subdata(in: offset ..< min(offset + TerminalTurn.inputLimit, bytes.count))
        try await TerminalInputCheck.verify()
        try TerminalInputCheck.write(chunk, to: terminal)
        wrote = true
      }
      if submit {
        try await TerminalInputCheck.verify()
        try TerminalInputCheck.write(Data([13]), to: terminal)
      }
    } catch where wrote {
      throw TerminalInputCheck.partial
    }
  }
}
