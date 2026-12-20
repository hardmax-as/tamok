import Foundation
import TamokProtocol

struct SheetRecipient: Equatable, Sendable {
  var nativeID: String?
  var shell: UUID?
  var process: BroadcastProcess?
  var foreground: SheetForeground?
}

protocol TerminalSheetSource: AnyObject, SessionSource {
  func sheetRecipient(_ id: String) async -> SheetRecipient?
  func sheetScreen(_ id: String) async throws -> String?
  func currentSheetRecipient(_ id: String) async -> SheetRecipient?
}

extension TerminalSheetSource {
  func currentSheetRecipient(_ id: String) async -> SheetRecipient? {
    await sheetRecipient(id)
  }
}

extension TerminalSheetSource where Self: TerminalBroadcastEvidence {
  func sheetAgent(_ id: String) async -> SheetRecipient? {
    guard let recipient = await broadcastRecipient(id) else { return nil }
    return SheetRecipient(nativeID: recipient.nativeID, shell: recipient.instance, process: recipient.process)
  }
}

extension TmuxSource: TerminalSheetSource {
  func sheetRecipient(_ id: String) async -> SheetRecipient? {
    if let agent = await sheetAgent(id) {
      return agent
    }
    guard let record = records[id] else { return nil }
    return .foreground(match: record.match, terminal: record.pane.pid, nativeID: record.enrichment?.agentSessionID)
  }

  func sheetScreen(_ id: String) async -> String? {
    guard let record = records[id] else { return nil }
    return await plainScreen(record)
  }
}

extension ZmxSource: TerminalSheetSource {
  func sheetRecipient(_ id: String) async -> SheetRecipient? {
    if let agent = await sheetAgent(id) {
      return agent
    }
    guard let record = try? await record(for: id) else { return nil }
    return .foreground(
      match: record.match,
      terminal: record.entry.pid,
      nativeID: record.enrichment?.agentSessionID,
      shell: record.instance
    )
  }

  func sheetScreen(_ id: String) async -> String? {
    guard let record = try? await record(for: id) else { return nil }
    return await plainScreen(record.entry)
  }
}

extension KeeperSource: TerminalSheetSource {
  func sheetScreen(_ id: String) async throws -> String? {
    try await screen(sessionID: id)?.vt
  }
}

extension FixtureSource: TerminalSheetSource {
  func sheetScreen(_ id: String) async throws -> String? {
    try await screen(sessionID: id)?.vt
  }

  func sheetRecipient(_ id: String) -> SheetRecipient? {
    guard let row = sessions[id], row.acceptsSheetInput else { return nil }
    return SheetRecipient(nativeID: row.agentSessionID, shell: row.terminalInstance)
  }
}

extension HerdrSource: TerminalSheetSource {
  private func recipient(_ pane: HerdrPane?) -> SheetRecipient? {
    guard let pane, pane.agentStatus != "blocked", pane.sessionKind == "id", let nativeID = pane.sessionValue,
          UUID(uuidString: nativeID) != nil, !pane.screenDetectionSkipped else { return nil }
    return SheetRecipient(nativeID: nativeID)
  }

  func sheetRecipient(_ id: String) async -> SheetRecipient? {
    await recipient(try? pane(for: id))
  }

  func currentSheetRecipient(_ id: String) async -> SheetRecipient? {
    guard let rows = try? await HerdrParsers.panes(call("pane.list")) else { return nil }
    return recipient(rows.first { "herdr:" + $0.paneId == id })
  }

  func sheetScreen(_ id: String) async throws -> String? {
    let pane = try await pane(for: id)
    return try await HerdrParsers.readText(call(
      "pane.read",
      ["pane_id": pane.paneId, "source": "visible", "format": "ansi"]
    ))
  }
}

extension KittySource: TerminalSheetSource {
  func sheetRecipient(_ id: String) -> SheetRecipient? {
    guard let record = records[id] else { return nil }
    return .foreground(match: record.match, terminal: record.window.pid, nativeID: record.enrichment?.agentSessionID)
  }

  func sheetScreen(_ id: String) async throws -> String? {
    guard let record = records[id] else { return nil }
    return try await screenText(record, ansi: false)
  }
}
