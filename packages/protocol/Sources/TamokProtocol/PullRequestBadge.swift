import Foundation

/// A pull request badge: "⑂ #3328", coloured by state, with ✓ for passing CI, ✕ for failures and • while running.
public struct PullRequestBadge: Codable, Equatable, Hashable, Sendable {
  public enum State: String, Codable, Equatable, Hashable, Sendable {
    case open
    case draft
    case merged
    case closed
    /// A state this app version does not know. Decoding never fails on a new value.
    case unknown

    public init(from decoder: any Decoder) throws {
      let raw = try decoder.singleValueContainer().decode(String.self)
      self = State(rawValue: raw) ?? .unknown
    }
  }

  /// Combined CI status of the PR's checks. Nil when it has none.
  public enum Checks: String, Codable, Equatable, Hashable, Sendable {
    case passing
    case failing
    case pending
    case unknown

    public init(from decoder: any Decoder) throws {
      let raw = try decoder.singleValueContainer().decode(String.self)
      self = Checks(rawValue: raw) ?? .unknown
    }

    /// GitHub check results that fail a PR's checks (check-run conclusions and commit-status states).
    public static let failingResults: Set<String> = [
      "FAILURE", "ERROR", "CANCELLED", "TIMED_OUT", "ACTION_REQUIRED", "STARTUP_FAILURE",
    ]
    /// Results that count as passed. Everything else (`PENDING`, `EXPECTED`, `IN_PROGRESS`, `QUEUED`) is unfinished.
    public static let passingResults: Set<String> = ["SUCCESS", "NEUTRAL", "SKIPPED"]

    /// One `statusCheckRollup` item's result: a check run's `conclusion` once it completed, else its `status`; a
    /// commit status (such as a locally posted `local-ci`) has only `state`. Upper-cased; empty when none.
    public static func result(conclusion: String?, state: String?, status: String?) -> String {
      let conclusion = conclusion.flatMap { $0.isEmpty ? nil : $0 }
      return (conclusion ?? state ?? status ?? "").uppercased()
    }

    /// Any failure → failing; else anything unfinished → pending; else passing. Nil without results.
    public static func rollup(_ results: some Sequence<String>) -> Checks? {
      var sawAny = false
      var sawPending = false
      for value in results {
        sawAny = true
        let value = value.uppercased()
        if failingResults.contains(value) {
          return .failing
        }
        if !passingResults.contains(value) {
          sawPending = true
        }
      }
      guard sawAny else { return nil }
      return sawPending ? .pending : .passing
    }
  }

  public var number: Int
  public var state: State
  public var checks: Checks?
  /// The PR's web URL, for display only; the app never fetches it on its own.
  public var url: String?

  public var title: String?
  public var failingCount: Int?
  public var checkRuns: [PullRequestCICheck]?
  public var metadata: PullRequestMetadata?
  /// True when the host supports a cache-only detail read. Absent from older hosts.
  public var detailsAvailable: Bool?

  public init(
    number: Int,
    state: State,
    checks: Checks? = nil,
    url: String? = nil,
    title: String? = nil,
    failingCount: Int? = nil,
    checkRuns: [PullRequestCICheck]? = nil,
    metadata: PullRequestMetadata? = nil,
    detailsAvailable: Bool? = nil
  ) {
    self.number = number
    self.state = state
    self.checks = checks
    self.url = url
    self.title = title
    self.failingCount = failingCount
    self.checkRuns = checkRuns
    self.metadata = metadata
    self.detailsAvailable = detailsAvailable
  }
}

/// Optional PR details from the same cached reading. The host caps Markdown at 20 KiB.
public struct PullRequestMetadata: Codable, Equatable, Hashable, Sendable {
  public enum ReviewDecision: String, Codable, Equatable, Hashable, Sendable {
    case approved
    case changesRequested
    case reviewRequired
    case unknown

    public init(from decoder: any Decoder) throws {
      let value = try decoder.singleValueContainer().decode(String.self)
      self = Self(rawValue: value) ?? .unknown
    }
  }

  public var body: String?
  public var bodyTruncated: Bool?
  public var labels: [String]?
  public var author: String?
  public var baseBranch: String?
  public var headBranch: String?
  public var reviewDecision: ReviewDecision?

  public init(
    body: String? = nil,
    bodyTruncated: Bool? = nil,
    labels: [String]? = nil,
    author: String? = nil,
    baseBranch: String? = nil,
    headBranch: String? = nil,
    reviewDecision: ReviewDecision? = nil
  ) {
    self.body = body
    self.bodyTruncated = bodyTruncated
    self.labels = labels
    self.author = author
    self.baseBranch = baseBranch
    self.headBranch = headBranch
    self.reviewDecision = reviewDecision
  }
}

/// Details carried by the cached badge. URLs are opened only by an explicit tap.
public struct PullRequestCICheck: Codable, Equatable, Hashable, Sendable {
  public var name: String
  public var state: PullRequestCheck.State
  public var durationSeconds: Double?
  public var url: String?

  public init(name: String, state: PullRequestCheck.State, durationSeconds: Double? = nil, url: String? = nil) {
    self.name = name
    self.state = state
    self.durationSeconds = durationSeconds
    self.url = url
  }
}
