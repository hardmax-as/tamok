import Foundation
import TamokProtocol

/// CheckRun and StatusContext details from the same bounded gh response as the row badge.
enum CICheckParser {
  static func parse(_ items: [[String: Any]]) -> [PullRequestCICheck] {
    let format = ISO8601DateFormatter()
    let checks = items.compactMap { item -> PullRequestCICheck? in
      guard let name = (item["name"] ?? item["context"]) as? String else { return nil }
      let start = (item["startedAt"] as? String).flatMap(format.date)
      let end = (item["completedAt"] as? String).flatMap(format.date)
      let seconds = start.flatMap { start in end.map { $0.timeIntervalSince(start) } }
      return PullRequestCICheck(
        name: String(name.prefix(80)), state: PullRequestDetailParser.state(item),
        durationSeconds: seconds.flatMap { $0 >= 0 ? $0 : nil },
        url: safeURL((item["detailsUrl"] ?? item["targetUrl"]) as? String)
      )
    }
    let order: [PullRequestCheck.State: Int] = [.failing: 0, .pending: 1, .unknown: 2, .passing: 3, .skipped: 4]
    return Array(checks.sorted {
      let left = order[$0.state] ?? 9, right = order[$1.state] ?? 9
      return left == right ? $0.name < $1.name : left < right
    }.prefix(WireLimits.maxPullRequestChecks))
  }

  static func safeURL(_ text: String?) -> String? {
    guard let text, text.count <= 512, !text.contains(where: \.isWhitespace),
          let url = URL(string: text), url.scheme == "https", url.host != nil,
          url.user == nil, url.password == nil else { return nil }
    return text
  }
}
