import Foundation

/// Where the Njunis daemon and its token are. Mirrors Njunis's own lookup: `NJUNIS_TOKEN_PATH`
/// (legacy `AIT_TOKEN_PATH`) or `<data home>/daemon-token`; `NJUNIS_DAEMON_PORT` (legacy `AIT_DAEMON_PORT`),
/// else `daemonPort:` in `<data home>/config.yaml`, else 41920. Data home: `~/.njunis`, or `~/.ait` when
/// that is missing. Always loopback (IPv4 127.0.0.1: the daemon does not answer on ::1).
public struct NjunisLocation: Sendable, Equatable {
  public static let defaultPort = 41920

  public var baseURL: URL
  public var tokenPath: String

  public init(baseURL: URL, tokenPath: String) {
    self.baseURL = baseURL
    self.tokenPath = tokenPath
  }

  public static func resolve(
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> NjunisLocation {
    let home = environment["HOME"].map { URL(fileURLWithPath: $0) }
      ?? FileManager.default.homeDirectoryForCurrentUser
    // Njunis API contract v1: data home ~/.njunis; ~/.ait only on machines that
    // were never migrated. NJUNIS_* env wins over the legacy AIT_* names.
    let njunisHome = home.appending(path: ".njunis")
    var isDirectory: ObjCBool = false
    let dataHome = FileManager.default.fileExists(atPath: njunisHome.path, isDirectory: &isDirectory)
      && isDirectory.boolValue ? njunisHome : home.appending(path: ".ait")
    let tokenPath = value(environment, "NJUNIS_TOKEN_PATH", "AIT_TOKEN_PATH").map { expand($0, home: home) }
      ?? dataHome.appending(path: "daemon-token").path
    var port = defaultPort
    if let value = value(environment, "NJUNIS_DAEMON_PORT", "AIT_DAEMON_PORT").flatMap(Int.init),
       (1 ... 65535).contains(value)
    {
      port = value
    } else {
      let configPath = value(environment, "AIT_CONFIG_PATH").map { expand($0, home: home) }
        ?? dataHome.appending(path: "config.yaml").path
      if let data = BoundedFile.head(configPath, maxBytes: 64 * 1024),
         let text = String(data: data, encoding: .utf8),
         let value = daemonPort(inConfig: text)
      {
        port = value
      }
    }
    let url = URL(string: "http://127.0.0.1:\(port)") ?? URL(fileURLWithPath: "/")
    return NjunisLocation(baseURL: url, tokenPath: tokenPath)
  }

  /// The first non-empty value among `names`.
  private static func value(_ environment: [String: String], _ names: String...) -> String? {
    names.lazy.compactMap { environment[$0] }.first { !$0.isEmpty }
  }

  /// The `daemonPort:` value of njunis's config.yaml (a top-level scalar), or nil.
  static func daemonPort(inConfig text: String) -> Int? {
    for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("daemonPort:") {
      let value = line.dropFirst("daemonPort:".count).trimmingCharacters(in: .whitespaces)
      if let port = Int(value), (1 ... 65535).contains(port) {
        return port
      }
    }
    return nil
  }

  private static func expand(_ path: String, home: URL) -> String {
    path.hasPrefix("~/") ? home.appending(path: String(path.dropFirst(2))).path : path
  }
}

/// Why a read from njunis failed. Carries no response bodies, amounts or token.
public enum NjunisError: Error, Equatable, Sendable {
  /// No token file: njunis is not installed for this user.
  case notInstalled
  /// The daemon did not answer (refused, timed out).
  case unreachable
  /// The daemon answered with this HTTP status (401: the token is wrong).
  case status(Int)
  /// The body was larger than the cap.
  case tooLarge
  /// The body was not the expected shape (a field moved or disappeared).
  case unexpectedShape
}

public enum NjunisReadWindow: Sendable {
  case live, history, planUsage
}

/// One local GET. The real one is `URLSessionNjunisTransport`; tests use a fake.
public protocol NjunisTransport: Sendable {
  /// Returns the HTTP status and at most `maxBytes` of body; throws `NjunisError`.
  func get(_ url: URL, bearer: String?, maxBytes: Int, window: NjunisReadWindow) async throws(NjunisError)
    -> (status: Int, body: Data)
}

/// Reads njunis's `/status` and `/roi`. The token is read from disk for every request, so a token
/// njunis rotates is picked up, and it is never kept in memory between polls.
public struct NjunisClient: Sendable {
  public static let maxResponseBytes = 1024 * 1024
  static let maxTokenBytes = 4096

  public let location: NjunisLocation
  let transport: any NjunisTransport
  let readToken: @Sendable (String) -> String?

  public init(
    location: NjunisLocation = .resolve(),
    transport: any NjunisTransport = URLSessionNjunisTransport(),
    readToken: @escaping @Sendable (String) -> String? = NjunisClient.tokenFromFile
  ) {
    self.location = location
    self.transport = transport
    self.readToken = readToken
  }

  /// The token file's first line, trimmed; nil when missing, empty or oversized.
  public static func tokenFromFile(_ path: String) -> String? {
    guard let data = BoundedFile.whole(path, maxBytes: maxTokenBytes), data.count <= maxTokenBytes,
          let text = String(data: data, encoding: .utf8)
    else { return nil }
    let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return token.isEmpty || token.contains(where: \.isNewline) ? nil : token
  }

  func apiVersion() async throws(NjunisError) -> Int {
    let health: NjunisHealth = try await get("/healthz", query: [], authenticated: false)
    return health.apiVersion
  }

  func planUsage(now: Date) async throws(NjunisError) -> NjunisPlanUsage {
    try await get("/plan-usage", query: Self.range(from: now - 7 * 86400, to: now), window: .planUsage)
  }

  func summary(
    from: Date,
    to: Date,
    window: NjunisReadWindow = .live
  ) async throws(NjunisError) -> NjunisSummary {
    try await get("/report/summary", query: Self.range(from: from, to: to), window: window)
  }

  public func status() async throws(NjunisError) -> NjunisStatus {
    try await get("/status", query: [])
  }

  public func roi(
    from: Date,
    to: Date,
    window: NjunisReadWindow = .live
  ) async throws(NjunisError) -> NjunisRoi {
    try await get("/roi", query: Self.range(from: from, to: to), window: window)
  }

  private static func range(from: Date, to: Date) -> [URLQueryItem] {
    [
      URLQueryItem(name: "from", value: String(milliseconds(from))),
      URLQueryItem(name: "to", value: String(milliseconds(to))),
    ]
  }

  static func milliseconds(_ date: Date) -> Int64 {
    Int64((date.timeIntervalSince1970 * 1000).rounded(.down))
  }

  private func get<T: Decodable>(
    _ path: String,
    query: [URLQueryItem],
    window: NjunisReadWindow = .live,
    authenticated: Bool = true
  ) async throws(NjunisError) -> T {
    let token = authenticated ? readToken(location.tokenPath) : nil
    if authenticated, token == nil {
      throw .notInstalled
    }
    var components = URLComponents(url: location.baseURL.appending(path: path), resolvingAgainstBaseURL: false)
    components?.queryItems = query.isEmpty ? nil : query
    guard let url = components?.url else {
      throw .unexpectedShape
    }
    let (status, body) = try await transport.get(url, bearer: token, maxBytes: Self.maxResponseBytes, window: window)
    guard status == 200 else {
      throw .status(status)
    }
    do {
      return try JSONDecoder().decode(T.self, from: body)
    } catch {
      throw .unexpectedShape
    }
  }
}

// MARK: - Response shapes (only the fields Tamok reads)

/// `GET /roi`: njunis's billed amounts per repo for a time range (`RoiReport`).
/// Required keys are required here too, so a renamed field fails the poll instead of reading as zero.
public struct NjunisRoi: Decodable, Sendable, Equatable {
  public struct Row: Decodable, Sendable, Equatable {
    /// Basename of the repo's git toplevel; the only repo key `/roi` exposes.
    public var repoName: String
    public var clientName: String?
    /// The union of agent activity in the range, in milliseconds.
    public var unionMs: Double
    /// `unionMs / 3_600_000 × client.hourlyRate`; null for unmapped or non-billable repos.
    public var billedAmount: Double?
    public var billedCurrency: String?

    public init(
      repoName: String,
      unionMs: Double,
      billedAmount: Double?,
      billedCurrency: String?,
      clientName: String? = nil
    ) {
      self.repoName = repoName
      self.clientName = clientName
      self.unionMs = unionMs
      self.billedAmount = billedAmount
      self.billedCurrency = billedCurrency
    }
  }

  public var rows: [Row]

  public init(rows: [Row]) {
    self.rows = rows
  }
}

extension NjunisRoi.Row {
  enum CodingKeys: CodingKey { case clientName, repoName, unionMs, billedAmount, billedCurrency }

  public init(from decoder: Decoder) throws {
    let keys = try decoder.container(keyedBy: CodingKeys.self)
    clientName = try keys.decode(String?.self, forKey: .clientName)
    repoName = try keys.decode(String.self, forKey: .repoName)
    unionMs = try keys.decode(Double.self, forKey: .unionMs)
    billedAmount = try keys.decode(Double?.self, forKey: .billedAmount)
    billedCurrency = try keys.decode(String?.self, forKey: .billedCurrency)
  }
}

/// `GET /status`: what njunis sees right now (`StatusResponse`).
public struct NjunisStatus: Decodable, Sendable, Equatable {
  public struct ActiveSession: Decodable, Sendable, Equatable {
    public var repoName: String
    /// Milliseconds since 1970 of the latest event of this session.
    public var lastActivityTs: Double

    public init(repoName: String, lastActivityTs: Double) {
      self.repoName = repoName
      self.lastActivityTs = lastActivityTs
    }
  }

  /// Milliseconds since 1970 when the daemon built the response.
  public var generatedAt: Double
  public var activeSessions: [ActiveSession]

  public init(generatedAt: Double, activeSessions: [ActiveSession]) {
    self.generatedAt = generatedAt
    self.activeSessions = activeSessions
  }
}

struct NjunisHealth: Decodable {
  let apiVersion: Int
  enum CodingKeys: CodingKey { case apiVersion }

  init(from decoder: Decoder) throws {
    let keys = try decoder.container(keyedBy: CodingKeys.self)
    apiVersion = try keys.contains(.apiVersion) ? keys.decode(Int.self, forKey: .apiVersion) : 1
  }
}

struct NjunisSummary: Decodable {
  struct Row: Decodable {
    let label: String
    let unionMs: Double
  }

  let totalMs: Double
  let breakdown: [Row]
}
