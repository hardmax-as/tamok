import Foundation

/// A fake njunis daemon for `tamok-host serve --fixtures`: two billable repos with agents working in
/// both, so the earnings card ticks in fixture mode without njunis installed. Invented numbers only.
public struct FixtureNjunisTransport: NjunisTransport {
  struct Repo {
    var client: String
    var name: String
    var rate: Double
    /// Hours already billed before the fixture started, per window.
    var today: Double
    var week: Double
    var month: Double
  }

  static let repos = [
    Repo(client: "North Studio", name: "tamok", rate: 1250, today: 2.5, week: 14, month: 52),
    Repo(client: "Fjord Works", name: "demo-app", rate: 950, today: 1.25, week: 9, month: 31),
  ]

  private let started: Date
  private let now: @Sendable () -> Date
  private let calendar: Calendar

  public init(
    started: Date = Date(),
    calendar: Calendar = EarningsWindows.calendar(),
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.started = started
    self.calendar = calendar
    self.now = now
  }

  /// An `NjunisClient` that talks to this fake (no token file needed).
  public static func client() -> NjunisClient {
    NjunisClient(
      location: NjunisLocation(baseURL: URL(fileURLWithPath: "/fixture"), tokenPath: "fixture"),
      transport: FixtureNjunisTransport(),
      readToken: { _ in "fixture" }
    )
  }

  public func get(
    _ url: URL,
    bearer _: String?,
    maxBytes _: Int,
    window _: NjunisReadWindow
  ) async throws(NjunisError) -> (status: Int, body: Data) {
    let time = now()
    let elapsed = max(0, time.timeIntervalSince(started)) / 3600
    let body: Data?
    if url.path.hasSuffix("/healthz") {
      body = Data(#"{"apiVersion":1}"#.utf8)
    } else if url.path.hasSuffix("/plan-usage") {
      let observed = NjunisClient.milliseconds(time) - 1000
      body = Data("""
      {"sources":[{"tool":"claude_code","availability":"observed","windows":[
        {"limitId":"","limitName":null,"planType":null,"windowMinutes":300,"latestPercent":42,
         "latestObservedAt":\(observed),"resetsAt":\(observed + 3_600_000)}
      ]}]}
      """.utf8)
    } else if url.path.hasSuffix("/status") {
      let sessions = Self.repos.map { repo in
        ["repoName": repo.name, "lastActivityTs": (time.timeIntervalSince1970 - 20) * 1000] as [String: Any]
      }
      body = try? JSONSerialization.data(withJSONObject: [
        "generatedAt": time.timeIntervalSince1970 * 1000,
        "activeSessions": sessions,
      ])
    } else {
      let from = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
        .first { $0.name == "from" }?.value.flatMap(Double.init) ?? 0
      let windows = EarningsWindows.starting(at: time, calendar: calendar)
      let rows = Self.repos.map { repo -> [String: Any] in
        let base = Self.isStart(from, of: windows.today) ? repo.today
          : Self.isStart(from, of: windows.week) ? repo.week : repo.month
        let hours = base + elapsed
        return [
          "clientName": repo.client,
          "repoName": repo.name,
          "unionMs": hours * 3_600_000,
          "billedAmount": hours * repo.rate,
          "billedCurrency": "NOK",
        ]
      }
      if url.path.hasSuffix("/report/summary") {
        let breakdown = rows.map { ["label": $0["repoName"], "unionMs": $0["unionMs"]] }
        let total = rows.compactMap { $0["unionMs"] as? Double }.reduce(0, +)
        body = try? JSONSerialization.data(withJSONObject: ["totalMs": total, "breakdown": breakdown])
      } else if url.path.hasSuffix("/roi") {
        body = try? JSONSerialization.data(withJSONObject: ["rows": rows])
      } else {
        return (404, Data())
      }
    }
    guard let body else { throw .unexpectedShape }
    return (200, body)
  }

  private static func isStart(_ milliseconds: Double, of date: Date) -> Bool {
    abs(milliseconds - date.timeIntervalSince1970 * 1000) < 1000
  }
}
