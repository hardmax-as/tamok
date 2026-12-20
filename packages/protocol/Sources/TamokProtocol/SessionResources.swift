import Foundation

// MARK: - Session resources (TAM-137)

/// CPU, memory, and listening dev-server ports of each session's process tree: the agent or shell, its children
/// such as builds, tests, and dev servers, and the terminal backend's own process (a zmx daemon, a keeper). The
/// host samples every five seconds, only while a connected client asked for it with `Hello.wantsResources`, and
/// never reads terminal content for it. Sent as `ServerFrame.sessionResources` without a seq: each sample replaces
/// the previous one. Added in v1 without a version bump; only an app that asked receives it.
public struct SessionResources: Codable, Equatable, Sendable {
  /// At most this many sessions per frame, the registry's own limit.
  public static let maxSessions = 500

  public var asOf: Date
  /// Keyed by session id. A session whose process tree the host does not know is absent.
  public var sessions: [String: SessionResourceUsage]

  public init(asOf: Date, sessions: [String: SessionResourceUsage]) {
    self.asOf = asOf
    self.sessions = sessions
  }
}

/// One TCP `LISTEN` loopback or wildcard port owned by a process in a session's process tree (`TAM-245`).
public struct ListeningPort: Codable, Equatable, Hashable, Identifiable, Sendable {
  public static let maxPortsPerSession = 16
  public static let maxProcessNameCharacters = 64
  public static let validPortRange = 1 ... 65535
  public static let allowedHosts: Set<String> = ["127.0.0.1", "::1", "0.0.0.0", "*"]

  public var port: Int
  /// Listening bind address reported by the OS (`"127.0.0.1"`, `"::1"`, `"0.0.0.0"`, or `"*"`).
  public var host: String
  /// Short process name (e.g. `"node"`, `"vite"`, `"python3"`), stripped of control characters.
  public var processName: String?
  /// Owning process ID when positive.
  public var pid: Int32?

  public var id: String {
    "\(host):\(port)"
  }

  public init(port: Int, host: String, processName: String? = nil, pid: Int32? = nil) {
    self.port = port
    self.host = host
    self.processName = processName
    self.pid = pid
  }

  /// Loopback host used when forwarding to this listening port on the remote Mac (never non-loopback).
  public var targetLoopbackHost: String {
    host == "::1" ? "::1" : "127.0.0.1"
  }

  /// Compact chip label such as `":3000"`.
  public var label: String {
    ":\(port)"
  }

  /// Validates and cleans untrusted fields; returns `nil` when `port` or `host` is outside the allow-list.
  public var sanitized: ListeningPort? {
    guard Self.validPortRange.contains(port) else { return nil }
    let normalizedHost = Self.normalizeHost(host)
    guard Self.allowedHosts.contains(normalizedHost) else { return nil }
    let cleanProcess = processName.flatMap(Self.sanitizeProcessName)
    let cleanPID = pid.flatMap { $0 > 0 ? $0 : nil }
    return ListeningPort(port: port, host: normalizedHost, processName: cleanProcess, pid: cleanPID)
  }

  /// Validates, deduplicates by `(port, targetLoopbackHost)`, sorts ascending by port, and caps to 16 entries.
  public static func sanitizedList(_ ports: [ListeningPort]) -> [ListeningPort] {
    var byKey: [String: ListeningPort] = [:]
    for raw in ports {
      guard let clean = raw.sanitized else { continue }
      let key = "\(clean.port)|\(clean.targetLoopbackHost)"
      if let existing = byKey[key] {
        // Prefer an explicit loopback bind (`127.0.0.1` / `::1`) or an entry carrying a process name.
        let existingExplicit = existing.host == "127.0.0.1" || existing.host == "::1"
        let cleanExplicit = clean.host == "127.0.0.1" || clean.host == "::1"
        if (!existingExplicit && cleanExplicit) || (existing.processName == nil && clean.processName != nil) {
          byKey[key] = clean
        }
      } else {
        byKey[key] = clean
      }
    }
    return Array(
      byKey.values
        .sorted { lhs, rhs in
          if lhs.port != rhs.port {
            return lhs.port < rhs.port
          }
          return lhs.host < rhs.host
        }
        .prefix(maxPortsPerSession)
    )
  }

  private static func normalizeHost(_ raw: String) -> String {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    switch trimmed {
    case "[::1]", "::1": return "::1"
    case "[::]", "::": return "*"
    default: return trimmed
    }
  }

  private static func sanitizeProcessName(_ raw: String) -> String? {
    let clean = raw.unicodeScalars.filter { scalar in
      scalar.value >= 0x20 && scalar.value != 0x7F && !(0x80 ... 0x9F).contains(scalar.value)
    }
    let text = String(String.UnicodeScalarView(clean)).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return nil }
    return String(text.prefix(maxProcessNameCharacters))
  }
}

/// One session's process tree in one sample.
public struct SessionResourceUsage: Codable, Equatable, Hashable, Sendable {
  /// Percent of one CPU core since the previous sample, so several busy cores give more than 100. Nil in the first
  /// sample that includes the session.
  public var cpuPercent: Double?
  /// The sum of each process's physical footprint, the figure Activity Monitor shows as Memory.
  public var memoryBytes: UInt64
  /// Processes in the tree, including any counted in `unreadable`.
  public var processes: Int
  /// Processes another user owns, such as the setuid `login` a terminal app starts in a session. macOS does not
  /// report their usage to the host, so they add nothing to the figures.
  public var unreadable: Int
  /// TCP `LISTEN` loopback/wildcard ports owned by processes in this session's tree (`TAM-245`).
  /// Absent (`nil`) from older hosts and when no ports are listening.
  public var listeningPorts: [ListeningPort]?

  public init(
    cpuPercent: Double?,
    memoryBytes: UInt64,
    processes: Int,
    unreadable: Int,
    listeningPorts: [ListeningPort]? = nil
  ) {
    self.cpuPercent = cpuPercent
    self.memoryBytes = memoryBytes
    self.processes = processes
    self.unreadable = unreadable
    self.listeningPorts = listeningPorts
  }
}
