import Foundation
import SwiftUI
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct WorkspaceFeedbackTests {
  @Test func adaptersAllowlistBlocksPathsHostnamesIPsAndSecrets() {
    let diagnostics = WorkspaceFeedbackDiagnostics(
      appVersion: "0.1.2 (42)",
      osVersion: "macOS 26.0.0",
      protocolVersion: "v1",
      activeAdapters: [
        "Claude",
        "CODEX",
        "gemini",
        "opencode",
        "zmx",
        "claude",
        "/Users/example/development/tamok",
        "mac-studio.tail999.ts.net",
        "100.100.100.100",
        "ghp_secret_token_xyz",
        "private-repo-name",
        "terminal screen output",
      ]
    )
    #expect(diagnostics.activeAdapters == ["claude", "codex", "gemini", "opencode", "zmx"])

    let json = diagnostics.prettyJSON
    #expect(json.contains("\"app_version\" : \"0.1.2 (42)\""))
    #expect(json.contains("\"os_version\" : \"macOS 26.0.0\""))
    #expect(json.contains("\"protocol_version\" : \"v1\""))
    for forbidden in [
      "/Users/", "tamok", "ts.net", "100.100.100.100", "ghp_secret", "private-repo", "terminal screen",
    ] {
      #expect(!json.contains(forbidden), "Diagnostics JSON leaked forbidden string: \(forbidden)")
    }
  }

  @Test func collectsOnlyAllowlistedAdaptersFromWorkspaceWithoutLeakingPathsOrHostnames() throws {
    let domain = "test-workspace-feedback-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }

    let secretFolder = "/Users/alice/secret-client-project"
    let shell = LocalShell(id: UUID(), folder: secretFolder, agent: .codex)
    try defaults.set(JSONEncoder().encode([shell]), forKey: "local.sessions")
    let local = LocalWorkspace(defaults: defaults, zmxCandidates: [])
    let workspace = Workspace(local: local)

    let diagnostics = WorkspaceFeedbackDiagnostics.collect(workspace: workspace)
    #expect(diagnostics.activeAdapters == ["codex"])
    #expect(diagnostics.osVersion.hasPrefix("macOS "))
    #expect(diagnostics.protocolVersion == "v\(ProtocolVersion.current)")
    #expect(!diagnostics.prettyJSON.contains("alice"))
    #expect(!diagnostics.prettyJSON.contains("secret-client-project"))
  }

  @Test func descriptionSanitizerSupportEmailURLAndCopyRespectOptIn() throws {
    let long = String(repeating: "x", count: 4500)
    #expect(
      WorkspaceFeedbackDiagnostics.sanitizeDescription(long).count
        == WorkspaceFeedbackDiagnostics.maxDescriptionCharacters
    )
    #expect(
      WorkspaceFeedbackDiagnostics.sanitizeDescription("  Hi\u{0000}\u{001B}!\nLine 2\tOK  ")
        == "Hi!\nLine 2\tOK"
    )

    let diagnostics = WorkspaceFeedbackDiagnostics(
      appVersion: "0.1.2 (42)",
      osVersion: "macOS 26.0.0",
      protocolVersion: "v1",
      activeAdapters: ["gemini", "zmx"]
    )
    let offURL = try #require(
      diagnostics.supportEmailURL(category: .bug, description: "Tab flicker\nDetails", includeDiagnostics: false)
    )
    #expect(offURL.absoluteString.hasPrefix("mailto:support@hardmax.no?"))
    #expect(!offURL.absoluteString.contains("github.com/hardmax-as/tamok"))
    let offComponents = try #require(URLComponents(url: offURL, resolvingAgainstBaseURL: false))
    #expect(offComponents.scheme == "mailto")
    #expect(offComponents.path == "support@hardmax.no")
    let offQuery = Dictionary(uniqueKeysWithValues: (offComponents.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    #expect(offQuery["subject"] == "[Tamok Bug] Tab flicker")
    #expect(offQuery["body"] == "Tab flicker\nDetails")
    #expect(offQuery["body"]?.contains("Diagnostics") == false)

    let onURL = try #require(
      diagnostics.supportEmailURL(category: .idea, description: "Shortcut idea", includeDiagnostics: true)
    )
    #expect(!onURL.absoluteString.contains("github.com/hardmax-as/tamok"))
    let onComponents = try #require(URLComponents(url: onURL, resolvingAgainstBaseURL: false))
    let onQuery = Dictionary(uniqueKeysWithValues: (onComponents.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    #expect(onQuery["subject"] == "[Tamok Idea] Shortcut idea")
    #expect(onQuery["body"]?.contains("\"gemini\"") == true)

    #expect(!diagnostics.formattedCopy(category: .other, description: "Hi", includeDiagnostics: false)
      .contains("Diagnostics:"))
    #expect(diagnostics.formattedCopy(category: .other, description: "Hi", includeDiagnostics: true)
      .contains("\"os_version\""))
  }

  @Test func supportEmailURLSanitizesControlCharactersAndCapsBodyLength() throws {
    let diagnostics = WorkspaceFeedbackDiagnostics(
      appVersion: "0.1.2 (42)",
      osVersion: "macOS 26.0.0",
      protocolVersion: "v1",
      activeAdapters: ["gemini", "zmx"]
    )
    let injected = try #require(
      diagnostics.supportEmailURL(
        category: .bug,
        description: "Tab\u{0000}\u{001B}\tflicker&bcc=evil@example.com\r\nDetails",
        includeDiagnostics: false
      )
    )
    let injectedComponents = try #require(URLComponents(url: injected, resolvingAgainstBaseURL: false))
    let injectedItems = injectedComponents.queryItems ?? []
    #expect(injectedItems.map(\.name) == ["subject", "body"])
    let injectedQuery = Dictionary(uniqueKeysWithValues: injectedItems.map { ($0.name, $0.value ?? "") })
    let subject = try #require(injectedQuery["subject"])
    #expect(subject == "[Tamok Bug] Tab flicker&bcc=evil@example.com")
    #expect(subject.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) })
    #expect(injectedQuery["body"] == "Tab\tflicker&bcc=evil@example.com\nDetails")

    let emptyURL = try #require(
      diagnostics.supportEmailURL(category: .other, description: " \u{0000}\n ", includeDiagnostics: false)
    )
    let emptyQuery = Dictionary(
      uniqueKeysWithValues: (URLComponents(url: emptyURL, resolvingAgainstBaseURL: false)?.queryItems ?? [])
        .map { ($0.name, $0.value ?? "") }
    )
    #expect(emptyQuery["subject"] == "[Tamok Other] Feedback")
    #expect(emptyQuery["body"] == "")

    let long = String(repeating: "x", count: 4500)
    let cappedOff = try #require(
      diagnostics.supportEmailURL(category: .bug, description: long, includeDiagnostics: false)
    )
    let cappedOffBody = URLComponents(url: cappedOff, resolvingAgainstBaseURL: false)?
      .queryItems?.first(where: { $0.name == "body" })?.value ?? ""
    #expect(cappedOffBody.count == WorkspaceFeedbackDiagnostics.maxMailtoBodyCharacters)

    let cappedOn = try #require(
      diagnostics.supportEmailURL(category: .bug, description: long, includeDiagnostics: true)
    )
    let cappedOnBody = URLComponents(url: cappedOn, resolvingAgainstBaseURL: false)?
      .queryItems?.first(where: { $0.name == "body" })?.value ?? ""
    #expect(cappedOnBody.count <= WorkspaceFeedbackDiagnostics.maxMailtoBodyCharacters)
    #expect(cappedOnBody.contains("\"os_version\""))
  }

  @Test func sentryEndpointValidatesHTTPSAndBuildsOfficialFeedbackEnvelope() throws {
    #expect(WorkspaceSentryFeedbackEndpoint(dsn: "") == nil)
    #expect(WorkspaceSentryFeedbackEndpoint(dsn: "http://key@o1.ingest.sentry.io/42") == nil)
    #expect(WorkspaceSentryFeedbackEndpoint(dsn: "https://o1.ingest.sentry.io/42") == nil)
    #expect(WorkspaceSentryFeedbackEndpoint(dsn: "https://key@o1.ingest.sentry.io/abc") == nil)

    let endpoint = try #require(
      WorkspaceSentryFeedbackEndpoint(dsn: "https://pub123@o77.ingest.de.sentry.io/98765")
    )
    #expect(endpoint.envelopeURL.absoluteString == "https://o77.ingest.de.sentry.io/api/98765/envelope/")

    let diagnostics = WorkspaceFeedbackDiagnostics(
      appVersion: "0.1.2 (42)",
      osVersion: "macOS 26.0.0",
      protocolVersion: "v1",
      activeAdapters: ["claude"]
    )
    let reqWith = try endpoint.makeRequest(
      category: .bug,
      description: "Inspector stuck",
      diagnostics: diagnostics,
      eventID: "fedcba9876543210fedcba9876543210",
      now: Date(timeIntervalSince1970: 1_796_800_000)
    )
    #expect(reqWith.httpMethod == "POST")
    #expect(reqWith.value(forHTTPHeaderField: "Content-Type") == "application/x-sentry-envelope")
    #expect(reqWith.value(forHTTPHeaderField: "X-Sentry-Auth")?.contains("sentry_key=pub123") == true)

    let bodyDataWith = try #require(reqWith.httpBody)
    let bodyWith = try #require(String(bytes: bodyDataWith, encoding: .utf8))
    let lines = bodyWith.split(separator: "\n")
    #expect(lines.count == 3)
    #expect(lines[1].contains("\"type\":\"feedback\""))
    #expect(lines[2].contains("[Bug] Inspector stuck"))
    #expect(lines[2].contains("\"tamok_diagnostics\""))

    let reqWithout = try endpoint.makeRequest(
      category: .idea,
      description: "No diag",
      diagnostics: nil,
      eventID: "fedcba9876543210fedcba9876543210",
      now: Date(timeIntervalSince1970: 1_796_800_000)
    )
    let bodyDataWithout = try #require(reqWithout.httpBody)
    let bodyWithout = try #require(String(bytes: bodyDataWithout, encoding: .utf8))
    #expect(!bodyWithout.contains("tamok_diagnostics"))
  }

  @Test func directFeedbackEndpointDefaultsToHTTPSAllowsDisableAndFormatsJSONPayload() throws {
    let defaultEndpoint = try #require(
      WorkspaceDirectFeedbackEndpoint.configured(infoDictionary: [:], environment: [:])
    )
    #expect(defaultEndpoint.url.absoluteString == WorkspaceDirectFeedbackEndpoint.defaultEndpointString)
    #expect(
      WorkspaceDirectFeedbackEndpoint.configured(
        infoDictionary: ["TamokFeedbackURL": "disabled"],
        environment: [:]
      ) == nil
    )
    #expect(
      WorkspaceDirectFeedbackEndpoint.configured(
        infoDictionary: [:],
        environment: ["TAMOK_FEEDBACK_URL": "off"]
      ) == nil
    )
    #expect(WorkspaceDirectFeedbackEndpoint(urlString: "http://tamok-notify.hardmax.no/v1/feedback") == nil)

    let diagnostics = WorkspaceFeedbackDiagnostics(
      appVersion: "0.2.9 (49)",
      osVersion: "macOS 26.2.0",
      protocolVersion: "v1",
      activeAdapters: ["claude", "keeper"]
    )
    let reqWith = try defaultEndpoint.makeRequest(
      category: .bug,
      description: "One-click feedback works",
      diagnostics: diagnostics
    )
    #expect(reqWith.httpMethod == "POST")
    #expect(reqWith.value(forHTTPHeaderField: "Content-Type") == "application/json")
    let bodyWithData = try #require(reqWith.httpBody)
    let bodyWith = try #require(String(bytes: bodyWithData, encoding: .utf8))
    #expect(bodyWith.contains("\"platform\":\"macos\""))
    #expect(bodyWith.contains("\"category\":\"bug\""))
    #expect(bodyWith.contains("\"description\":\"One-click feedback works\""))
    #expect(bodyWith.contains("\"active_adapters\":[\"claude\",\"keeper\"]"))

    let reqWithout = try defaultEndpoint.makeRequest(
      category: .idea,
      description: "No diagnostics attached",
      diagnostics: nil
    )
    let bodyWithoutData = try #require(reqWithout.httpBody)
    let bodyWithout = try #require(String(bytes: bodyWithoutData, encoding: .utf8))
    #expect(!bodyWithout.contains("\"diagnostics\""))
    #expect(throws: URLError.self) {
      _ = try defaultEndpoint.makeRequest(category: .other, description: "hi", diagnostics: nil)
    }
  }

  @Test func feedbackSheetRendersOffscreen() {
    let diagnostics = WorkspaceFeedbackDiagnostics(
      appVersion: "0.1.2 (42)",
      osVersion: "macOS 26.0.0",
      protocolVersion: "v1",
      activeAdapters: ["claude", "gemini"]
    )
    let disabledRenderer = ImageRenderer(content: WorkspaceFeedbackSheet(diagnostics: diagnostics, endpoint: nil))
    disabledRenderer.scale = 1
    #expect(disabledRenderer.cgImage != nil)

    let configuredRenderer = ImageRenderer(content: WorkspaceFeedbackSheet(diagnostics: diagnostics))
    configuredRenderer.scale = 1
    #expect(configuredRenderer.cgImage != nil)
  }
}
