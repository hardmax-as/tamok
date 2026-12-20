import Foundation
import TamokProtocol

/// A baseline and cooldown per PR, shared by all sessions showing it. Missing readings do not reset
/// either: a transient gh failure must not turn a recovery into a first reading.
struct CIAlerts {
  struct Alert {
    var identity: String
    var session: SessionSummary
    var badge: PullRequestBadge

    func message(hostName: String, preview: Bool) -> PushMessage {
      let title = "CI \(badge.checks == .failing ? "failed" : "recovered") · #\(badge.number)"
      let check = badge.checkRuns?.first { $0.state == .failing } ?? badge.checkRuns?.first
      let repo = session.repoRoot.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Repository"
      let duration = check?.durationSeconds.map { " · \(Int($0)) s" } ?? ""
      let detail = check.map { " · \(PushPreviewText.clean($0.name, limit: 80))" } ?? ""
      return PushMessage(
        body: PushBody(
          aps: .init(alert: .init(title: title, body: ""), sound: "default", threadID: "tamok-ci"),
          tamok: .init(host: String(hostName.prefix(64)), session: PushReference.forSession(session.id))
        ),
        preview: preview ? PushPreviewContent(
          title: title, body: PushPreviewText.clean(repo, limit: 80) + detail + duration
        ).capped : nil,
        relay: RelayPushContent(
          kind: badge.checks == .failing ? .ciFailed : .ciRecovered,
          agent: session.agent,
          session: PushReference.forSession(session.id)
        )
      )
    }
  }

  private var current: [String: PullRequestBadge.Checks] = [:]
  private var lastResult: [String: PullRequestBadge.Checks] = [:]
  private var sent: [String: Date] = [:]

  mutating func observe(_ session: SessionSummary, at now: Date, enabled: Bool) -> Alert? {
    guard let badge = session.inboxRow?.pullRequest, let url = badge.url,
          let status = badge.checks, status != .unknown else { return nil }
    let previous = current.updateValue(status, forKey: url)
    // Pending reruns preserve the last result. Consume results even when alerts are muted or limited.
    let previousResult = lastResult[url]
    if status == .passing || status == .failing {
      lastResult[url] = status
    }
    sent = sent.filter { now.timeIntervalSince($0.value) < 600 }
    guard enabled, badge.state == .open, let previous, sent[url] == nil else { return nil }
    let failed = status == .failing && (previous == .pending || previous == .passing)
    let recovered = status == .passing && previousResult == .failing
    guard failed || recovered else { return nil }
    sent[url] = now
    return Alert(identity: url, session: session, badge: badge)
  }
}
