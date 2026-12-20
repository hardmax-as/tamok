import Foundation

/// Direct HTTPS feedback endpoint backed by Hardmax AS's notifications Worker (`TAM-148`, `TAM-258`).
/// Open-source forks can override or disable submission via `TamokFeedbackURL` in `Info.plist`
/// (or `TAMOK_FEEDBACK_URL` in the environment, using `"disabled"` or `"off"` to turn off).
nonisolated struct WorkspaceDirectFeedbackEndpoint: Equatable, Sendable {
  static let defaultEndpointString = "https://tamok-notify.hardmax.no/v1/feedback"
  static let minDescriptionCharacters = 3

  let url: URL

  static func configured(
    infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> Self? {
    let override = (infoDictionary?["TamokFeedbackURL"] as? String) ?? environment["TAMOK_FEEDBACK_URL"]
    if let override {
      let trimmed = override.trimmingCharacters(in: .whitespacesAndNewlines)
      let lower = trimmed.lowercased()
      if lower == "disabled" || lower == "off" {
        return nil
      }
      if !trimmed.isEmpty {
        return Self(urlString: trimmed)
      }
    }
    return Self(urlString: defaultEndpointString)
  }

  init?(urlString raw: String) {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
          let components = URLComponents(string: trimmed),
          components.scheme?.lowercased() == "https",
          let host = components.host, !host.isEmpty,
          let parsed = components.url
    else { return nil }
    url = parsed
  }

  private struct Payload: Encodable {
    let platform = "macos"
    let category: String
    let description: String
    let diagnostics: WorkspaceFeedbackDiagnostics?
  }

  func makeRequest(
    category: WorkspaceFeedbackCategory,
    description: String,
    diagnostics: WorkspaceFeedbackDiagnostics?
  ) throws -> URLRequest {
    let message = WorkspaceFeedbackDiagnostics.sanitizeDescription(description)
    guard message.count >= Self.minDescriptionCharacters else {
      throw URLError(.badURL)
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let body = try encoder.encode(Payload(
      category: category.rawValue,
      description: message,
      diagnostics: diagnostics
    ))
    var request = URLRequest(url: url, timeoutInterval: 15)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = body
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

/// Active feedback transport used by `WorkspaceFeedbackSheet`: prefers the direct HTTPS feedback
/// relay so one-click Send Feedback works out of the box, falling back to Sentry if disabled.
nonisolated enum WorkspaceFeedbackSubmission: Equatable, Sendable {
  case direct(WorkspaceDirectFeedbackEndpoint)
  case sentry(WorkspaceSentryFeedbackEndpoint)

  static func configured(
    infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> Self? {
    if let direct = WorkspaceDirectFeedbackEndpoint.configured(
      infoDictionary: infoDictionary,
      environment: environment
    ) {
      return .direct(direct)
    }
    if let sentry = WorkspaceSentryFeedbackEndpoint.configured(
      infoDictionary: infoDictionary,
      environment: environment
    ) {
      return .sentry(sentry)
    }
    return nil
  }

  func submit(
    category: WorkspaceFeedbackCategory,
    description: String,
    diagnostics: WorkspaceFeedbackDiagnostics?,
    session: URLSession = .shared
  ) async throws {
    switch self {
    case let .direct(endpoint):
      try await endpoint.submit(
        category: category,
        description: description,
        diagnostics: diagnostics,
        session: session
      )
    case let .sentry(endpoint):
      try await endpoint.submit(
        category: category,
        description: description,
        diagnostics: diagnostics,
        session: session
      )
    }
  }
}
