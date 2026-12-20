import Foundation
@testable import Tamok
import Testing

@Suite(.timeLimit(.minutes(5)))
struct FeedbackDiagnosticsTests {
  @Test func adaptersAllowlistDropsPathsHostnamesIPsTokensAndSecrets() {
    let raw = [
      "Claude",
      "codex",
      "GEMINI",
      "opencode",
      "zmx",
      "claude",
      "/Users/example/development/secret-repo",
      "dev-macbook.tail1234.ts.net",
      "100.64.12.34",
      "sk-ant-secret-token-12345",
      "my-private-repo",
      "transcript line with prompt",
    ]
    let diagnostics = FeedbackDiagnostics(
      appVersion: "0.1.2 (42)",
      osVersion: "iOS 26.0.0",
      protocolVersion: "v1",
      activeAdapters: raw
    )
    #expect(diagnostics.activeAdapters == ["claude", "codex", "gemini", "opencode", "zmx"])

    let json = diagnostics.prettyJSON
    #expect(json.contains("\"app_version\" : \"0.1.2 (42)\""))
    #expect(json.contains("\"os_version\" : \"iOS 26.0.0\""))
    #expect(json.contains("\"protocol_version\" : \"v1\""))
    for forbidden in [
      "/Users/", "secret-repo", "ts.net", "100.64.12.34", "sk-ant-", "my-private-repo", "transcript",
    ] {
      #expect(!json.contains(forbidden), "Diagnostics JSON leaked forbidden token: \(forbidden)")
    }
  }

  @Test func descriptionSanitizerCapsLengthAndStripsControlCharacters() {
    let oversized = String(repeating: "a", count: 5000)
    #expect(FeedbackDiagnostics.sanitizeDescription(oversized).count == FeedbackDiagnostics.maxDescriptionCharacters)

    let withControls = "  Hello\u{0000}\u{001B} world\nline 2\tindented  "
    #expect(FeedbackDiagnostics.sanitizeDescription(withControls) == "Hello world\nline 2\tindented")
  }

  @Test func supportEmailURLAndCopyRespectOptInDiagnosticsToggle() throws {
    let diagnostics = FeedbackDiagnostics(
      appVersion: "0.1.2 (42)",
      osVersion: "iOS 26.0.0",
      protocolVersion: "v1",
      activeAdapters: ["claude", "zmx"]
    )
    let withoutDiag = try #require(
      diagnostics.supportEmailURL(category: .bug, description: "Crash on open\nMore details", includeDiagnostics: false)
    )
    #expect(withoutDiag.absoluteString.hasPrefix("mailto:support@hardmax.no?"))
    #expect(!withoutDiag.absoluteString.contains("github.com/hardmax-as/tamok"))
    let componentsOff = try #require(URLComponents(url: withoutDiag, resolvingAgainstBaseURL: false))
    #expect(componentsOff.scheme == "mailto")
    #expect(componentsOff.path == "support@hardmax.no")
    let queryOff = Dictionary(uniqueKeysWithValues: (componentsOff.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    #expect(queryOff["subject"] == "[Tamok Bug] Crash on open")
    #expect(queryOff["body"] == "Crash on open\nMore details")
    #expect(queryOff["body"]?.contains("Diagnostics") == false)

    let withDiag = try #require(
      diagnostics.supportEmailURL(category: .idea, description: "Add dark icon", includeDiagnostics: true)
    )
    #expect(!withDiag.absoluteString.contains("github.com/hardmax-as/tamok"))
    let componentsOn = try #require(URLComponents(url: withDiag, resolvingAgainstBaseURL: false))
    let queryOn = Dictionary(uniqueKeysWithValues: (componentsOn.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    #expect(queryOn["subject"] == "[Tamok Idea] Add dark icon")
    #expect(queryOn["body"]?.contains("app_version") == true)
    #expect(queryOn["body"]?.contains("claude") == true)

    let copiedOff = diagnostics.formattedCopy(category: .other, description: "Note", includeDiagnostics: false)
    #expect(!copiedOff.contains("Diagnostics:"))
    let copiedOn = diagnostics.formattedCopy(category: .other, description: "Note", includeDiagnostics: true)
    #expect(copiedOn.contains("Diagnostics:") && copiedOn.contains("\"protocol_version\""))
  }

  @Test func supportEmailURLSanitizesControlCharactersAndCapsBodyLength() throws {
    let diagnostics = FeedbackDiagnostics(
      appVersion: "0.1.2 (42)",
      osVersion: "iOS 26.0.0",
      protocolVersion: "v1",
      activeAdapters: ["claude", "zmx"]
    )
    let injected = try #require(
      diagnostics.supportEmailURL(
        category: .bug,
        description: "Crash\u{0000}\u{001B}\ton open&bcc=evil@example.com\r\nMore details",
        includeDiagnostics: false
      )
    )
    let injectedComponents = try #require(URLComponents(url: injected, resolvingAgainstBaseURL: false))
    let injectedItems = injectedComponents.queryItems ?? []
    #expect(injectedItems.map(\.name) == ["subject", "body"])
    let injectedQuery = Dictionary(uniqueKeysWithValues: injectedItems.map { ($0.name, $0.value ?? "") })
    let subject = try #require(injectedQuery["subject"])
    #expect(subject == "[Tamok Bug] Crash on open&bcc=evil@example.com")
    #expect(subject.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) })
    #expect(injectedQuery["body"] == "Crash\ton open&bcc=evil@example.com\nMore details")

    let emptyDesc = try #require(
      diagnostics.supportEmailURL(category: .other, description: "   \u{0000}\n  ", includeDiagnostics: false)
    )
    let emptyQuery = Dictionary(
      uniqueKeysWithValues: (URLComponents(url: emptyDesc, resolvingAgainstBaseURL: false)?.queryItems ?? [])
        .map { ($0.name, $0.value ?? "") }
    )
    #expect(emptyQuery["subject"] == "[Tamok Other] Feedback")
    #expect(emptyQuery["body"] == "")

    let oversized = String(repeating: "a", count: 5000)
    let cappedOff = try #require(
      diagnostics.supportEmailURL(category: .bug, description: oversized, includeDiagnostics: false)
    )
    let cappedOffBody = URLComponents(url: cappedOff, resolvingAgainstBaseURL: false)?
      .queryItems?.first(where: { $0.name == "body" })?.value ?? ""
    #expect(cappedOffBody.count == FeedbackDiagnostics.maxMailtoBodyCharacters)

    let cappedOn = try #require(
      diagnostics.supportEmailURL(category: .bug, description: oversized, includeDiagnostics: true)
    )
    let cappedOnBody = URLComponents(url: cappedOn, resolvingAgainstBaseURL: false)?
      .queryItems?.first(where: { $0.name == "body" })?.value ?? ""
    #expect(cappedOnBody.count <= FeedbackDiagnostics.maxMailtoBodyCharacters)
    #expect(cappedOnBody.contains("\"protocol_version\""))
  }

  @Test func sentryEndpointParsesHTTPSOnlyAndFormatsOfficialFeedbackEnvelope() throws {
    #expect(SentryFeedbackEndpoint(dsn: "") == nil)
    #expect(SentryFeedbackEndpoint(dsn: "http://pub@o1.ingest.sentry.io/123") == nil)
    #expect(SentryFeedbackEndpoint(dsn: "https://o1.ingest.sentry.io/123") == nil)
    #expect(SentryFeedbackEndpoint(dsn: "https://pub@o1.ingest.sentry.io/not-numeric") == nil)

    let endpoint = try #require(SentryFeedbackEndpoint(dsn: "https://abcdef1234@o99.ingest.de.sentry.io/456789"))
    #expect(endpoint.envelopeURL.absoluteString == "https://o99.ingest.de.sentry.io/api/456789/envelope/")

    let diagnostics = FeedbackDiagnostics(
      appVersion: "0.1.2 (42)",
      osVersion: "iOS 26.0.0",
      protocolVersion: "v1",
      activeAdapters: ["gemini"]
    )
    let requestWithDiag = try endpoint.makeRequest(
      category: .bug,
      description: "Button clipped",
      diagnostics: diagnostics,
      eventID: "0123456789abcdef0123456789abcdef",
      now: Date(timeIntervalSince1970: 1_796_800_000)
    )
    #expect(requestWithDiag.httpMethod == "POST")
    #expect(requestWithDiag.value(forHTTPHeaderField: "Content-Type") == "application/x-sentry-envelope")
    #expect(requestWithDiag.value(forHTTPHeaderField: "X-Sentry-Auth")?.contains("sentry_key=abcdef1234") == true)

    let bodyData = try #require(requestWithDiag.httpBody)
    let body = try #require(String(bytes: bodyData, encoding: .utf8))
    let lines = body.split(separator: "\n")
    #expect(lines.count == 3)
    #expect(lines[1].contains("\"type\":\"feedback\""))
    #expect(lines[2].contains("[Bug] Button clipped"))
    #expect(lines[2].contains("\"tamok_diagnostics\""))
    #expect(lines[2].contains("\"gemini\""))

    let requestNoDiag = try endpoint.makeRequest(
      category: .other,
      description: "Hello",
      diagnostics: nil,
      eventID: "0123456789abcdef0123456789abcdef",
      now: Date(timeIntervalSince1970: 1_796_800_000)
    )
    let bodyNoDiagData = try #require(requestNoDiag.httpBody)
    let bodyNoDiag = try #require(String(bytes: bodyNoDiagData, encoding: .utf8))
    #expect(!bodyNoDiag.contains("tamok_diagnostics"))
  }

  @Test func directFeedbackEndpointDefaultsToHTTPSAllowsDisableAndFormatsJSONPayload() throws {
    let defaultEndpoint = try #require(
      TamokDirectFeedbackEndpoint.configured(infoDictionary: [:], environment: [:])
    )
    #expect(defaultEndpoint.url.absoluteString == TamokDirectFeedbackEndpoint.defaultEndpointString)
    #expect(
      TamokDirectFeedbackEndpoint.configured(
        infoDictionary: ["TamokFeedbackURL": "disabled"],
        environment: [:]
      ) == nil
    )
    #expect(TamokDirectFeedbackEndpoint(urlString: "http://tamok-notify.hardmax.no/v1/feedback") == nil)

    let diagnostics = FeedbackDiagnostics(
      appVersion: "1.0.2 (50)",
      osVersion: "iOS 26.2.0",
      protocolVersion: "v1",
      activeAdapters: ["claude"]
    )
    let reqWith = try defaultEndpoint.makeRequest(
      category: .idea,
      description: "Great mobile approvals",
      diagnostics: diagnostics
    )
    #expect(reqWith.httpMethod == "POST")
    #expect(reqWith.value(forHTTPHeaderField: "Content-Type") == "application/json")
    let bodyWithData = try #require(reqWith.httpBody)
    let bodyWith = try #require(String(bytes: bodyWithData, encoding: .utf8))
    #expect(bodyWith.contains("\"platform\":\"ios\""))
    #expect(bodyWith.contains("\"category\":\"idea\""))
    #expect(bodyWith.contains("\"active_adapters\":[\"claude\"]"))

    let reqWithout = try defaultEndpoint.makeRequest(
      category: .other,
      description: "Plain message",
      diagnostics: nil
    )
    let bodyWithoutData = try #require(reqWithout.httpBody)
    let bodyWithout = try #require(String(bytes: bodyWithoutData, encoding: .utf8))
    #expect(!bodyWithout.contains("diagnostics"))
    #expect(throws: URLError.self) {
      _ = try defaultEndpoint.makeRequest(category: .bug, description: "no", diagnostics: nil)
    }
  }
}
