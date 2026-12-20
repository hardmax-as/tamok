import Foundation
import TamokProtocol

/// Locates an optional local loopback plan-usage daemon (`GET http://127.0.0.1:<port>/plan-usage`).
///
/// Mirrors the host's loopback discovery read-only: when no local token file exists, `fetch` returns
/// immediately without making a network request. Tokens and raw response bodies are never logged.
nonisolated struct LocalPlanUsageLocation: Sendable, Equatable {
  static let defaultPort = 41920

  let baseURL: URL
  let tokenPath: String

  static func resolve(
    home: URL = FileManager.default.homeDirectoryForCurrentUser,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> LocalPlanUsageLocation {
    let primaryHome = home.appending(path: ".njunis")
    var isDir: ObjCBool = false
    let dataHome = FileManager.default.fileExists(atPath: primaryHome.path, isDirectory: &isDir) && isDir.boolValue
      ? primaryHome : home.appending(path: ".ait")
    let tokenPath = firstValue(environment, "NJUNIS_TOKEN_PATH", "AIT_TOKEN_PATH").map { expand($0, home: home) }
      ?? dataHome.appending(path: "daemon-token").path
    let port = resolvePort(dataHome: dataHome, home: home, environment: environment)
    let url = URL(string: "http://127.0.0.1:\(port)") ?? URL(fileURLWithPath: "/")
    return LocalPlanUsageLocation(baseURL: url, tokenPath: tokenPath)
  }

  private static func resolvePort(dataHome: URL, home: URL, environment: [String: String]) -> Int {
    if let raw = firstValue(environment, "NJUNIS_DAEMON_PORT", "AIT_DAEMON_PORT"),
       let port = Int(raw), (1 ... 65535).contains(port)
    {
      return port
    }
    let configPath = firstValue(environment, "AIT_CONFIG_PATH").map { expand($0, home: home) }
      ?? dataHome.appending(path: "config.yaml").path
    guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: configPath)) else {
      return defaultPort
    }
    defer { try? handle.close() }
    guard let data = try? handle.read(upToCount: 64 * 1024),
          let text = String(data: data, encoding: .utf8),
          let port = daemonPort(inConfig: text)
    else { return defaultPort }
    return port
  }

  static func daemonPort(inConfig text: String) -> Int? {
    for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("daemonPort:") {
      let value = line.dropFirst("daemonPort:".count).trimmingCharacters(in: .whitespaces)
      if let port = Int(value), (1 ... 65535).contains(port) {
        return port
      }
    }
    return nil
  }

  private static func firstValue(_ env: [String: String], _ names: String...) -> String? {
    names.lazy.compactMap { env[$0] }.first { !$0.isEmpty }
  }

  private static func expand(_ path: String, home: URL) -> String {
    path.hasPrefix("~/") ? home.appending(path: String(path.dropFirst(2))).path : path
  }
}

/// Decodes and merges loopback `/plan-usage` windows with Workspace's native file/CLI readings.
nonisolated enum LocalPlanUsageReader {
  private static let maxTokenBytes = 4096
  private static let maxResponseBytes = 256 * 1024
  private static let maxWindowsPerAgent = 8

  private struct Payload: Decodable {
    let sources: [Source]
  }

  private struct Source: Decodable {
    let tool: String
    let availability: String
    let windows: [Window]
  }

  private struct Window: Decodable {
    let limitId: String
    let limitName: String?
    let planType: String?
    let windowMinutes: Int
    let latestPercent: Double?
    let latestObservedAt: Double
    let resetsAt: Double?

    func reading(agent: String, now: Date) -> UsageWindow {
      let model = limitName.map(cleanName).flatMap { $0.isEmpty ? nil : $0 }
      let captured = Date(timeIntervalSince1970: latestObservedAt / 1000)
      let reset = resetsAt.map { Date(timeIntervalSince1970: $0 / 1000) }
      let age = now.timeIntervalSince(captured)
      let fresh = (0 ..< UsageWindow.claudeFreshInterval).contains(age)
      let current = fresh && reset.map { $0 > now } != false
      let percent = latestPercent.flatMap { (0 ... 100).contains($0) ? $0 : nil }
      let id = makeWindowID(agent: agent, model: model)
      var reading = UsageWindow(
        id: id, agent: agent, windowMinutes: windowMinutes, model: model,
        percentUsed: current ? percent : nil,
        resetsAt: reset,
        plan: planType.map(cleanName), capturedAt: captured
      )
      if agent == "claude" || agent == "gemini", age >= UsageWindow.claudeFreshInterval, let reset, reset > now {
        reading.lastKnownPercent = percent
      }
      return reading
    }

    private func makeWindowID(agent: String, model: String?) -> String {
      let pool = cleanName(limitId)
      if agent == "claude" {
        let kind = switch windowMinutes {
        case 10080: model == nil ? "weekly_all" : "weekly_scoped"
        case 300: "session"
        default: String(windowMinutes)
        }
        return (pool.isEmpty ? "claude:\(kind)" : "claude:pool:\(pool):\(windowMinutes)")
          + (model.map { ":\($0)" } ?? "")
      }
      if agent == "gemini" {
        let kind = switch windowMinutes {
        case 300: "5h"
        case 10080: "weekly"
        default: String(windowMinutes)
        }
        let lowered = pool.lowercased()
        let standard = lowered.isEmpty || [
          "gemini", "antigravity", "gemini-5h", "gemini-weekly", "gemini_5h", "gemini_weekly",
        ].contains(lowered)
        return standard ? "gemini:\(kind)" : "gemini:\(pool):\(kind)"
      }
      return "codex:\(pool.isEmpty ? "codex" : pool):\(windowMinutes)"
    }
  }

  /// Queries the optional loopback `/plan-usage` endpoint when a local token file is present.
  /// Returns `[]` when no token file is configured, `nil` on timeout/transport/decode failure so callers keep
  /// previously known windows, or the decoded windows on HTTP 200.
  static func fetch(
    home: URL = FileManager.default.homeDirectoryForCurrentUser,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    now: Date
  ) async -> [UsageWindow]? {
    let location = LocalPlanUsageLocation.resolve(home: home, environment: environment)
    guard let token = readToken(at: location.tokenPath) else { return [] }
    let toMs = Int64(now.timeIntervalSince1970 * 1000)
    let fromMs = Int64(now.addingTimeInterval(-7 * 86400).timeIntervalSince1970 * 1000)
    var components = URLComponents(url: location.baseURL.appending(path: "plan-usage"), resolvingAgainstBaseURL: false)
    components?.queryItems = [
      URLQueryItem(name: "from", value: String(fromMs)),
      URLQueryItem(name: "to", value: String(toMs)),
    ]
    guard let url = components?.url else { return nil }
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 12
    config.timeoutIntervalForResource = 15
    let session = URLSession(configuration: config)
    defer { session.finishTasksAndInvalidate() }
    guard let (data, response) = try? await session.data(for: request),
          let http = response as? HTTPURLResponse, http.statusCode == 200,
          data.count <= maxResponseBytes
    else { return nil }
    return parseValidated(data, now: now)
  }

  /// Best-effort trigger asking the optional local daemon to ingest fresh readings before a manual Refresh.
  static func triggerRefresh(
    home: URL = FileManager.default.homeDirectoryForCurrentUser,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    now: Date
  ) async {
    let location = LocalPlanUsageLocation.resolve(home: home, environment: environment)
    guard let token = readToken(at: location.tokenPath) else { return }
    let url = location.baseURL.appending(path: "plan-usage/refresh")
    let toMs = Int64(now.timeIntervalSince1970 * 1000)
    let fromMs = Int64(now.addingTimeInterval(-7 * 86400).timeIntervalSince1970 * 1000)
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
    request.httpMethod = "POST"
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.httpBody = Data("{\"from\":\(fromMs),\"to\":\(toMs)}".utf8)
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 8
    config.timeoutIntervalForResource = 10
    let session = URLSession(configuration: config)
    defer { session.finishTasksAndInvalidate() }
    _ = try? await session.data(for: request)
  }

  static func parse(_ data: Data, now: Date) -> [UsageWindow] {
    parseValidated(data, now: now) ?? []
  }

  private static func parseValidated(_ data: Data, now: Date) -> [UsageWindow]? {
    guard data.count <= maxResponseBytes,
          let payload = try? JSONDecoder().decode(Payload.self, from: data)
    else { return nil }
    var windows: [UsageWindow] = []
    for (tool, agent) in [("claude_code", "claude"), ("codex", "codex"), ("antigravity", "gemini")] {
      guard let source = payload.sources.first(where: { $0.tool == tool }),
            source.availability == "observed"
      else { continue }
      for item in source.windows.prefix(maxWindowsPerAgent) where item.windowMinutes > 0 {
        let reading = item.reading(agent: agent, now: now)
        if agent == "codex" || agent == "gemini", let at = reading.capturedAt, now.timeIntervalSince(at) > 86400 {
          continue
        }
        windows.append(reading)
      }
    }
    return windows
  }

  /// Merges live loopback readings into native file/CLI windows, preferring fresher live values.
  static func merge(live: [UsageWindow], into native: [UsageWindow], at now: Date) -> [UsageWindow] {
    guard !live.isEmpty else { return native }
    var result = native
    for reading in live {
      mergeOne(reading, into: &result, at: now)
    }
    return ordered(result)
  }

  /// Drops Claude's placeholder once a real Claude window exists, and orders windows Claude, Codex, Gemini, others.
  static func ordered(_ windows: [UsageWindow]) -> [UsageWindow] {
    var result = windows
    if result.contains(where: { $0.agent == "claude" && $0.windowMinutes != nil }) {
      result.removeAll { $0.id == LocalUsageMetricsParsers.claudeUnknown.id }
    }
    let claude = result.filter { $0.agent == "claude" }
    let codex = result.filter { $0.agent == "codex" }
    let gemini = result.filter { $0.agent == "gemini" }
    let other = result.filter { !["claude", "codex", "gemini"].contains($0.agent) }
    return claude + codex + gemini + other
  }

  private static func mergeOne(_ live: UsageWindow, into result: inout [UsageWindow], at now: Date) {
    guard let index = result.firstIndex(where: { live.matchesAccountWindow($0, now: now) }) else {
      guard result.filter({ $0.agent == live.agent }).count < maxWindowsPerAgent else { return }
      var distinct = live
      var suffix = 2
      while result.contains(where: { $0.id == distinct.id }) {
        distinct.id = "\(live.id)#\(suffix)"
        suffix += 1
      }
      result.append(distinct)
      return
    }
    let local = result[index]
    let captured = live.capturedAt ?? .distantPast
    let localCapture = local.capturedAt ?? .distantPast
    let preferred = captured > localCapture || (captured == localCapture && live.agent == "claude")
    guard live.observation(at: now).percent != nil,
          local.observation(at: now).percent == nil || preferred
    else { return }
    var chosen = live
    chosen.id = local.id
    chosen.plan = live.plan ?? local.plan
    result[index] = chosen
  }

  private static func readToken(at path: String) -> String? {
    guard FileManager.default.fileExists(atPath: path),
          let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path))
    else { return nil }
    defer { try? handle.close() }
    guard let data = try? handle.read(upToCount: maxTokenBytes + 1), data.count <= maxTokenBytes,
          let text = String(data: data, encoding: .utf8)
    else { return nil }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  private static func cleanName(_ text: String) -> String {
    let filtered = text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
    return String(String.UnicodeScalarView(filtered))
      .split(whereSeparator: \.isNewline)
      .joined(separator: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
