import Foundation
import TamokProtocol

extension PermissionRequest {
  var carriesQuestion: Bool {
    kind == .question || tool == "AskUserQuestion"
  }

  var terminalReview: Self {
    var card = self
    card.question = nil
    card.choices = []
    card.refusalChoice = nil
    card.pages = nil
    card.summary = "Question pending"
    card.detail = "Read and answer the question in the terminal on the Mac."
    card.evidenceComplete = false
    return card
  }

  func withinQuestionBudget() -> Self {
    guard carriesQuestion else { return self }
    let size = try? WireCoding.wireEncoder().encode(self).count
    return (size ?? Int.max) <= WireLimits.maxFrameBytes / 4 ? self : terminalReview
  }
}

extension SessionRegistry {
  /// Use the same cards for both the incremental update and the next reconnect snapshot.
  static func fitQuestions(_ rows: inout [String: SessionSummary]) {
    guard rows.values.contains(where: { $0.pendingPermission?.carriesQuestion == true }) else { return }
    let encoder = WireCoding.wireEncoder()
    let envelope = ServerFrame.snapshot(seq: .max, sessions: [])
    var total = (try? encoder.encode(envelope).count) ?? WireLimits.maxFrameBytes
    var savings: [(id: String, bytes: Int)] = []
    for (id, row) in rows {
      guard let size = try? encoder.encode(row).count else { continue }
      total += size + 1
      guard let card = row.pendingPermission, card.carriesQuestion else { continue }
      var compact = row
      compact.pendingPermission = card.terminalReview
      if let smaller = try? encoder.encode(compact).count, smaller < size {
        savings.append((id, size - smaller))
      }
    }
    for candidate in savings.sorted(by: { ($0.bytes, $0.id) > ($1.bytes, $1.id) }) {
      guard total > WireLimits.maxFrameBytes else { break }
      let compact = rows[candidate.id]?.pendingPermission?.terminalReview
      rows[candidate.id]?.pendingPermission = compact
      total -= candidate.bytes
    }
  }
}
