import Foundation
import TamokClient
import TamokProtocol

nonisolated enum WorkspaceFeedbackCategory: String, CaseIterable, Identifiable, Sendable {
  case bug
  case idea
  case other

  var id: String {
    rawValue
  }

  var title: String {
    switch self {
    case .bug: "Bug"
    case .idea: "Idea"
    case .other: "Other"
    }
  }
}

/// Strictly allowlisted diagnostics payload for Mac Workspace feedback (TAM-258).
/// Never includes transcripts, terminal output, file paths, repo names, hostnames, Tailscale IPs, tokens or secrets.
nonisolated struct WorkspaceFeedbackDiagnostics: Codable, Equatable, Sendable {
  static let maxDescriptionCharacters = 4000
  static let maxMailtoBodyCharacters = 3200
  static let supportEmailAddress = "support@hardmax.no"
  static let allowedAdapters = Set([
    "claude", "codex", "gemini", "opencode", "pi", "kimi", "orca",
    "zmx", "tmux", "herdr", "rex", "plain", "keeper",
  ])

  let appVersion: String
  let osVersion: String
  let protocolVersion: String
  let activeAdapters: [String]

  enum CodingKeys: String, CodingKey {
    case appVersion = "app_version"
    case osVersion = "os_version"
    case protocolVersion = "protocol_version"
    case activeAdapters = "active_adapters"
  }

  init(appVersion: String, osVersion: String, protocolVersion: String, activeAdapters: [String]) {
    self.appVersion = Self.sanitizeVersion(appVersion)
    self.osVersion = Self.sanitizeVersion(osVersion)
    self.protocolVersion = Self.sanitizeVersion(protocolVersion)
    self.activeAdapters = Self.sanitizeAdapters(activeAdapters)
  }

  @MainActor
  static func collect(workspace: Workspace) -> Self {
    let info = Bundle.main.infoDictionary
    let short = info?["CFBundleShortVersionString"] as? String ?? "0"
    let build = info?["CFBundleVersion"] as? String ?? "0"
    let os = ProcessInfo.processInfo.operatingSystemVersion
    var rawAdapters: [String] = []
    if let local = workspace.local {
      if local.rosta != nil {
        rawAdapters.append("keeper")
      }
      if local.backend != nil {
        rawAdapters.append("zmx")
      }
      for shell in local.sessions {
        if let name = Self.adapterName(for: shell.mark) {
          rawAdapters.append(name)
        }
      }
    }
    for host in workspace.hosts where host.endpoint != nil {
      for session in host.store.sessions.values {
        rawAdapters.append(session.agent)
        rawAdapters.append(session.source)
      }
      for tool in host.store.hostSettings?.tools ?? [] where tool.state == .connected {
        rawAdapters.append(tool.id)
      }
      for tool in host.store.hostSettings?.machine ?? [] where tool.state == .connected {
        rawAdapters.append(tool.id)
      }
    }
    return Self(
      appVersion: "\(short) (\(build))",
      osVersion: "macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
      protocolVersion: "v\(ProtocolVersion.current)",
      activeAdapters: rawAdapters
    )
  }

  private static func adapterName(for mark: AgentIdentity.Mark?) -> String? {
    switch mark {
    case .claude: "claude"
    case .codex: "codex"
    case .gemini: "gemini"
    case .opencode: "opencode"
    case .pi: "pi"
    case .kimi: "kimi"
    case .shell, .other, nil: nil
    }
  }

  static func sanitizeAdapters(_ raw: [String]) -> [String] {
    var result: Set<String> = []
    for entry in raw {
      var normalized = entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      if normalized.hasSuffix("-hooks") {
        normalized = String(normalized.dropLast("-hooks".count))
      }
      if allowedAdapters.contains(normalized) {
        result.insert(normalized)
      }
    }
    return result.sorted()
  }

  static func sanitizeVersion(_ raw: String) -> String {
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " ._-()"))
    let cleaned = String(raw.unicodeScalars.filter { allowed.contains($0) })
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return cleaned.isEmpty ? "unknown" : String(cleaned.prefix(48))
  }

  static func sanitizeDescription(_ raw: String) -> String {
    let filtered = raw.unicodeScalars.filter { scalar in
      scalar == "\n" || scalar == "\t" || !CharacterSet.controlCharacters.contains(scalar)
    }
    let trimmed = String(String.UnicodeScalarView(filtered)).trimmingCharacters(in: .whitespacesAndNewlines)
    return String(trimmed.prefix(maxDescriptionCharacters))
  }

  var prettyJSON: String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    guard let data = try? encoder.encode(self), let text = String(data: data, encoding: .utf8) else {
      return "{}"
    }
    return text
  }

  func formattedCopy(category: WorkspaceFeedbackCategory, description: String, includeDiagnostics: Bool) -> String {
    let message = Self.sanitizeDescription(description)
    var lines = ["Category: \(category.title)", "", message]
    if includeDiagnostics {
      lines.append("")
      lines.append("Diagnostics:")
      lines.append("```json")
      lines.append(prettyJSON)
      lines.append("```")
    }
    return lines.joined(separator: "\n")
  }

  func supportEmailURL(category: WorkspaceFeedbackCategory, description: String, includeDiagnostics: Bool) -> URL? {
    let message = Self.sanitizeDescription(description)
    let rawFirstLine = (message.split(whereSeparator: \.isNewline).first.map(String.init) ?? "")
      .replacingOccurrences(of: "\t", with: " ")
    let cleanFirstLine = String(
      rawFirstLine.unicodeScalars.filter {
        !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0)
      }
    ).trimmingCharacters(in: .whitespacesAndNewlines)
    let subject = cleanFirstLine.isEmpty
      ? "[Tamok \(category.title)] Feedback"
      : "[Tamok \(category.title)] \(cleanFirstLine.prefix(72))"

    let body: String
    if includeDiagnostics {
      let block = "Diagnostics:\n\(prettyJSON)"
      if message.isEmpty {
        body = String(block.prefix(Self.maxMailtoBodyCharacters))
      } else {
        let separator = "\n\n"
        let maxMessageCharacters = max(0, Self.maxMailtoBodyCharacters - block.count - separator.count)
        let boundedMessage = String(message.prefix(maxMessageCharacters))
        let combined = boundedMessage.isEmpty ? block : "\(boundedMessage)\(separator)\(block)"
        body = String(combined.prefix(Self.maxMailtoBodyCharacters))
      }
    } else {
      body = String(message.prefix(Self.maxMailtoBodyCharacters))
    }

    var components = URLComponents()
    components.scheme = "mailto"
    components.path = Self.supportEmailAddress
    components.queryItems = [
      URLQueryItem(name: "subject", value: subject),
      URLQueryItem(name: "body", value: body),
    ]
    return components.url
  }
}

/// Official Sentry User Feedback envelope parser and submitter (zero third-party SDK dependency).
nonisolated struct WorkspaceSentryFeedbackEndpoint: Equatable, Sendable {
  let dsn: String
  let publicKey: String
  let envelopeURL: URL

  static func configured(
    infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> Self? {
    let raw = (infoDictionary?["TamokSentryDSN"] as? String) ?? environment["SENTRY_DSN"]
    return raw.flatMap(Self.init(dsn:))
  }

  init?(dsn raw: String) {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
          let components = URLComponents(string: trimmed),
          components.scheme?.lowercased() == "https",
          let key = components.user, !key.isEmpty,
          let host = components.host, !host.isEmpty
    else { return nil }
    let segments = components.path.split(separator: "/").map(String.init)
    guard let projectID = segments.last, !projectID.isEmpty, projectID.allSatisfy(\.isNumber) else {
      return nil
    }
    let prefix = segments.dropLast().joined(separator: "/")
    var target = URLComponents()
    target.scheme = "https"
    target.host = host
    target.port = components.port
    target.path = (prefix.isEmpty ? "" : "/\(prefix)") + "/api/\(projectID)/envelope/"
    guard let url = target.url else { return nil }
    dsn = trimmed
    publicKey = key
    envelopeURL = url
  }

  func makeRequest(
    category: WorkspaceFeedbackCategory,
    description: String,
    diagnostics: WorkspaceFeedbackDiagnostics?,
    eventID: String = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
    now: Date = Date()
  ) throws -> URLRequest {
    let message = WorkspaceFeedbackDiagnostics.sanitizeDescription(description)
    let iso = ISO8601DateFormatter().string(from: now)
    let header: [String: Any] = ["event_id": eventID, "sent_at": iso, "dsn": dsn]
    let itemHeader: [String: Any] = ["type": "feedback", "content_type": "application/json"]
    var contexts: [String: Any] = [
      "feedback": ["message": "[\(category.title)] \(message)"],
    ]
    if let diagnostics {
      contexts["tamok_diagnostics"] = [
        "app_version": diagnostics.appVersion,
        "os_version": diagnostics.osVersion,
        "protocol_version": diagnostics.protocolVersion,
        "active_adapters": diagnostics.activeAdapters,
      ]
    }
    let payload: [String: Any] = [
      "event_id": eventID,
      "level": "info",
      "platform": "cocoa",
      "timestamp": now.timeIntervalSince1970,
      "contexts": contexts,
    ]
    let lines = try [header, itemHeader, payload].map { obj -> String in
      let data = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
      guard let text = String(bytes: data, encoding: .utf8) else {
        throw URLError(.cannotDecodeContentData)
      }
      return text
    }
    var request = URLRequest(url: envelopeURL, timeoutInterval: 15)
    request.httpMethod = "POST"
    request.setValue("application/x-sentry-envelope", forHTTPHeaderField: "Content-Type")
    request.setValue(
      "Sentry sentry_version=7, sentry_key=\(publicKey), sentry_client=tamok-feedback/1.0",
      forHTTPHeaderField: "X-Sentry-Auth"
    )
    request.httpBody = Data((lines.joined(separator: "\n") + "\n").utf8)
    return request
  }

  func submit(
    category: WorkspaceFeedbackCategory,
    description: String,
    diagnostics: WorkspaceFeedbackDiagnostics?,
    session: URLSession = .shared
  ) async throws {
    let request = try makeRequest(category: category, description: description, diagnostics: diagnostics)
    let (_, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
      throw URLError(.badServerResponse)
    }
  }
}
