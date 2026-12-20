import Foundation
import TamokProtocol

/// A W row describes the keeper's selected record. The keeper has already ranked the tree and resolved app.
struct KeeperRow {
  enum Invalid: Error { case row }

  static let maxBytes = 2400
  var report: ProgramStatusReport?

  init(bytes: [UInt8]) throws {
    guard bytes.count < Self.maxBytes else { throw Invalid.row }
    if bytes.elementsEqual("none".utf8) {
      return
    }
    let fields = bytes.split(separator: 9, maxSplits: 6, omittingEmptySubsequences: false)
    guard fields.count == 6,
          let stateName = String(bytes: fields[0], encoding: .ascii),
          let state = ProgramStatusReport.State(rawValue: stateName),
          state != .clear
    else { throw Invalid.row }
    var report = ProgramStatusReport(state: state, id: "")
    if !fields[1].isEmpty {
      guard state == .blocked, let name = String(bytes: fields[1], encoding: .ascii),
            let kind = ProgramStatusReport.Kind(rawValue: name)
      else { throw Invalid.row }
      report.kind = kind
    }
    if !fields[2].isEmpty {
      guard state == .working || state == .blocked, fields[2].count <= 3,
            fields[2].allSatisfy({ (48 ... 57).contains($0) }),
            let text = String(bytes: fields[2], encoding: .ascii), let progress = Int(text), progress <= 100
      else { throw Invalid.row }
      report.progress = progress
    }
    if !fields[3].isEmpty {
      guard fields[3].count <= ProgramStatusReport.maxAppBytes, let app = String(bytes: fields[3], encoding: .ascii),
            app.wholeMatch(of: /[a-zA-Z0-9_.+\-]{1,32}/) != nil else { throw Invalid.row }
      report.app = app
    }
    report.title = try Self.label(fields[4], limit: ProgramStatusReport.maxTitleDecoded)
    report.msg = try Self.label(fields[5], limit: ProgramStatusReport.maxMsgDecoded)
    self.report = report
  }

  private static func label(_ bytes: ArraySlice<UInt8>, limit: Int) throws -> String? {
    guard bytes.count <= limit, let text = String(bytes: bytes, encoding: .utf8),
          !text.unicodeScalars.contains(where: {
            [.control, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
          })
    else { throw Invalid.row }
    // Keep a joiner inside an emoji sequence. Strip isolated joiners and other format controls.
    let visible = text.replacingOccurrences(
      of: #"(\p{Extended_Pictographic}[\uFE0E\uFE0F\p{Emoji_Modifier}]*\u200D)(?=\p{Extended_Pictographic})|\p{Cf}"#,
      with: "$1", options: .regularExpression
    ).trimmingCharacters(in: .whitespaces)
    return visible.isEmpty ? nil : visible
  }

  func session(id: String, previous: SessionSummary?, now: Date) -> SessionSummary {
    let state = report.map(ProgramStatusRecords.sessionState) ?? .unknown
    let date = previous.flatMap { $0.state == state ? $0.updatedAt : nil } ?? now
    var row = SessionSummary(
      id: id, title: report?.title ?? id, agent: report?.app ?? "terminal", source: KeeperSource.sourceID,
      cwd: nil, state: state, statusSource: .programStatus, updatedAt: date, preview: report?.msg
    )
    if let report {
      row.applyProgramStatus(.init(
        state: state, activity: (report.msg ?? report.title).map(ActivityLine.cap),
        app: report.app, changedAt: date
      ))
    }
    return row
  }
}
