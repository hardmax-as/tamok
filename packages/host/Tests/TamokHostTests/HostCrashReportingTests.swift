import Foundation
@testable import TamokHost
import Testing
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Privacy-first crash reporting tests for `tamok-host` (TAM-257): opt-in (off unless config.json turns it on), no-op
/// without DSN, config/env/fixtures opt-out, strict PII/path/URL/IP/secret scrubbing, and valid Sentry v7 envelopes.
@Suite(.timeLimit(.minutes(5)))
struct HostCrashReportingTests {
  private struct SampleError: Error, CustomStringConvertible {
    let description: String
  }

  @Test func dsnValidatesHTTPSAndRedactsDescription() throws {
    #expect(HostSentryDSN(rawValue: "") == nil)
    #expect(HostSentryDSN(rawValue: "http://pub@o1.ingest.de.sentry.io/42") == nil)
    #expect(HostSentryDSN(rawValue: "https://o1.ingest.de.sentry.io/42") == nil)
    #expect(HostSentryDSN(rawValue: "https://pub@o1.ingest.de.sentry.io/notanumber") == nil)

    let dsn = try #require(HostSentryDSN(rawValue: "https://pub123@o99.ingest.de.sentry.io/456789"))
    #expect(dsn.envelopeURL.absoluteString == "https://o99.ingest.de.sentry.io/api/456789/envelope/")
    #expect(dsn.description == "<redacted-dsn>")
    #expect(!dsn.description.contains("pub123"))
  }

  @Test func scrubberRedactsPathsURLsIPsTokensAndSensitiveKeys() {
    let raw = [
      "Failed opening file:///Users/alice/secret/repo.txt /Users/alice/dev/secret-repo/file.swift "
        + "and ~/Library/Keychains/login.keychain",
      "author alice@example.com host https://my-mac.tail1234.ts.net:47800/v1/ws wss://box.ts.net/ws",
      "peer 100.64.12.34:47800 and fd7a:115c:a1e0::1234",
      "Authorization: Bearer abcdef1234567890 sk-secret123456 lin_api_abc1234567 ghp_1234567890abcdef",
      "gho_abcdef123456 sntrys_abcdef1234567890 token=supersecret123",
      "digest deadbeef0123456789abcdef0123456789abcdef",
      "home /home/bob/work and /private/tmp/sock",
    ].joined(separator: " | ")

    let scrubbed = HostCrashScrubber.scrubString(raw, maxLength: 2048)
    for forbidden in [
      "file:///Users/alice", "/Users/alice", "~/Library", "/home/bob", "/private/tmp",
      "alice@example.com", "my-mac.tail1234.ts.net", "box.ts.net", "100.64.12.34", "fd7a:115c:a1e0::1234",
      "abcdef1234567890", "sk-secret123456", "lin_api_abc1234567", "ghp_1234567890abcdef",
      "gho_abcdef123456", "sntrys_abcdef1234567890", "supersecret123",
      "deadbeef0123456789abcdef0123456789abcdef",
    ] {
      #expect(!scrubbed.contains(forbidden), "leaked sensitive value: \(forbidden)")
    }
    #expect(scrubbed.contains("<path>"))
    #expect(scrubbed.contains("<url>"))
    #expect(scrubbed.contains("<email>"))
    #expect(scrubbed.contains("<ip>"))
    #expect(scrubbed.contains("<redacted>"))

    let dict = HostCrashScrubber.scrubDictionary([
      "tamok.component": "serve",
      "transcript": "secret conversation",
      "terminal_screen": "ls -la",
      "prompt": "fix auth",
      "draft": "wip text",
      "command": "rm -rf",
      "stdin": "secret",
      "stdout": "secret",
      "cookie": "sid=1",
      "authorization": "Bearer xyz",
      "device_app_hash": "abc",
      "safe_note": "error at /Users/alice/app",
    ])
    #expect(dict == ["tamok.component": "serve", "safe_note": "error at <path>"])
  }

  @Test func noOpWithoutDSNOrWhenDisabledOrInFixtures() async throws {
    let dir = try makeTempDirectory()
    var config = HostConfig(dataDirectory: dir)
    let env = ["TAMOK_SENTRY_DSN": "https://pub@o1.ingest.de.sentry.io/123"]
    let sent = RequestBox()
    let spy: HostCrashReporter.Transport = { request in
      await sent.append(request)
      return 200
    }

    // No DSN -> no-op.
    let noDSN = HostCrashReporter.configured(
      config: config,
      fixtures: false,
      environment: [:],
      allowInTests: true,
      transport: spy
    )
    #expect(await noDSN.captureError(SampleError(description: "boom"), component: "serve") == false)

    // Fixtures -> no-op even with DSN.
    let fixtures = HostCrashReporter.configured(
      config: config, fixtures: true, environment: env, allowInTests: true, transport: spy
    )
    #expect(await fixtures.captureError(SampleError(description: "boom"), component: "serve") == false)

    // Config disabled -> no-op even with DSN.
    config.crashReportingEnabled = false
    let disabled = HostCrashReporter.configured(
      config: config, fixtures: false, environment: env, allowInTests: true, transport: spy
    )
    #expect(await disabled.captureError(SampleError(description: "boom"), component: "serve") == false)

    // Default test-process detection -> no-op when allowInTests is false.
    config.crashReportingEnabled = true
    let testGuarded = HostCrashReporter.configured(
      config: config, fixtures: false, environment: env.merging(["XCTestConfigurationFilePath": "/tmp/x"]) { $1 },
      allowInTests: false, transport: spy
    )
    #expect(await testGuarded.captureError(SampleError(description: "boom"), component: "serve") == false)
    #expect(await sent.all().isEmpty)
  }

  @Test func enabledReporterSendsScrubbedEnvelopeAndHonorsRuntimeOptOut() async throws {
    let dir = try makeTempDirectory()
    var config = HostConfig(dataDirectory: dir)
    config.crashReportingEnabled = true
    let env = ["TAMOK_SENTRY_DSN": "https://pub999@o42.ingest.de.sentry.io/777"]
    let captured = RequestBox()
    let reporter = HostCrashReporter.configured(
      config: config, fixtures: false, environment: env, allowInTests: true
    ) { request in
      await captured.append(request)
      return 200
    }

    let ok = await reporter.captureError(
      SampleError(description: "failed at /Users/example/code via https://mac.tail1.ts.net Bearer secret12345678"),
      component: "serve",
      level: "fatal",
      tags: ["prompt": "must-strip", "tamok.mode": "real"]
    )
    #expect(ok)
    let requests = await captured.all()
    #expect(requests.count == 1)
    let request = try #require(requests.first)
    #expect(request.url?.absoluteString == "https://o42.ingest.de.sentry.io/api/777/envelope/")
    #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/x-sentry-envelope")
    #expect(request.value(forHTTPHeaderField: "X-Sentry-Auth")?.contains("sentry_key=pub999") == true)
    let body = try #require(request.httpBody.flatMap { String(bytes: $0, encoding: .utf8) })
    let lines = body.split(separator: "\n")
    #expect(lines.count == 3)
    let eventLine = String(lines[2])
    #expect(!eventLine.contains("/Users/example"))
    #expect(!eventLine.contains("mac.tail1.ts.net"))
    #expect(!eventLine.contains("secret12345678"))
    #expect(!eventLine.contains("must-strip"))
    #expect(!eventLine.contains("\"user\""))
    #expect(!eventLine.contains("\"request\""))
    #expect(!eventLine.contains("\"extra\""))
    #expect(!eventLine.contains("\"server_name\""))
    #expect(eventLine.contains("<path>"))
    #expect(eventLine.contains("<url>"))
    #expect(eventLine.contains("<redacted>"))

    // Runtime opt-out immediately drops events without touching transport.
    await reporter.setEnabled(false)
    let dropped = await reporter.captureError(SampleError(description: "after opt out"), component: "serve")
    #expect(!dropped)
    #expect(await captured.all().count == 1)
  }

  @Test func freshConfigKeepsCrashReportingOffEvenWithADSN() async throws {
    let dir = try makeTempDirectory()
    #expect(!HostConfig(dataDirectory: dir).crashReportingEnabled)
    let fresh = try HostConfig.load(environment: ["TAMOK_DATA_DIR": dir.path])
    #expect(!fresh.crashReportingEnabled)

    try Data("{\"hostName\": \"studio\"}".utf8).write(to: dir.appendingPathComponent("config.json"))
    let unrelated = try HostConfig.load(environment: ["TAMOK_DATA_DIR": dir.path])
    #expect(!unrelated.crashReportingEnabled)

    let sent = RequestBox()
    let reporter = HostCrashReporter.configured(
      config: unrelated, fixtures: false, environment: ["TAMOK_SENTRY_DSN": "https://pub@o1.ingest.de.sentry.io/123"],
      allowInTests: true
    ) { request in
      await sent.append(request)
      return 200
    }
    #expect(await reporter.captureError(SampleError(description: "boom"), component: "serve") == false)
    #expect(await sent.all().isEmpty)
  }

  @Test func hostConfigLoadsCrashReportingFlagAndEnvOverride() throws {
    let dir = try makeTempDirectory()
    let configURL = dir.appendingPathComponent("config.json")
    try Data("{\"crashReportingEnabled\": false}".utf8).write(to: configURL)
    let disabled = try HostConfig.load(environment: ["TAMOK_DATA_DIR": dir.path])
    #expect(!disabled.crashReportingEnabled)

    try Data("{\"crashReportingEnabled\": true}".utf8).write(to: configURL)
    let enabled = try HostConfig.load(environment: ["TAMOK_DATA_DIR": dir.path])
    #expect(enabled.crashReportingEnabled)

    let envOff = try HostConfig.load(environment: ["TAMOK_DATA_DIR": dir.path, "TAMOK_CRASH_REPORTING": "0"])
    #expect(!envOff.crashReportingEnabled)

    // The environment can only withdraw consent, never give it.
    try Data("{}".utf8).write(to: configURL)
    let envOn = try HostConfig.load(environment: ["TAMOK_DATA_DIR": dir.path, "TAMOK_CRASH_REPORTING": "1"])
    #expect(!envOn.crashReportingEnabled)
  }

  @Test func dictionaryCapAndEnvelopeByteBoundAreEnforced() async throws {
    var largeTags: [String: String] = [:]
    for index in 0 ..< 50 {
      largeTags[String(format: "k%02d", index)] = String(repeating: "v", count: 140)
    }
    let scrubbed = HostCrashScrubber.scrubDictionary(largeTags)
    #expect(scrubbed.count == HostCrashScrubber.maxDictionaryEntries)
    #expect(scrubbed["k00"] != nil && scrubbed["k31"] != nil && scrubbed["k32"] == nil)

    let dsn = try #require(HostSentryDSN(rawValue: "https://pub999@o42.ingest.de.sentry.io/777"))
    let reporter = HostCrashReporter(dsn: dsn, enabled: true)
    let event = HostCrashEvent(
      exceptionType: "FatalError",
      exceptionValue: "disk full",
      tags: largeTags,
      context: largeTags
    )
    let full = try #require(await reporter.buildEnvelopeRequest(for: event))
    #expect((full.httpBody?.count ?? 0) <= HostCrashReporter.maxEnvelopeBytes)

    // When optional tags/context push over a tight bound, reporter strips them and still sends core event.
    let trimmed = try #require(await reporter.buildEnvelopeRequest(for: event, maxBytes: 1024))
    let trimmedBody = try #require(trimmed.httpBody)
    #expect(trimmedBody.count <= 1024)
    #expect(String(bytes: trimmedBody, encoding: .utf8)?.contains("k00") == false)

    // When even the minimal event exceeds the cap, reporter refuses to send it.
    let rejected = try await reporter.buildEnvelopeRequest(for: event, maxBytes: 64)
    #expect(rejected == nil)
  }

  @Test func defaultSessionIsEphemeralWithShortTimeoutsNoCookiesAndNoRedirects() throws {
    let config = HostCrashReporter.makeDefaultSessionConfiguration()
    #expect(config.timeoutIntervalForRequest == 3)
    #expect(config.timeoutIntervalForResource == 5)
    #expect(!config.httpShouldSetCookies)
    #expect(config.httpCookieAcceptPolicy == .never)
    #expect(config.httpCookieStorage == nil)
    #expect(config.urlCache == nil)
    #expect(config.urlCredentialStorage == nil)

    let delegate = HostCrashNoRedirectDelegate()
    let url = try #require(URL(string: "https://o42.ingest.de.sentry.io/api/777/envelope/"))
    let response = try #require(HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: nil))
    let session = URLSession(configuration: config)
    defer { session.invalidateAndCancel() }
    let task = session.dataTask(with: URLRequest(url: url))
    var redirected: URLRequest? = URLRequest(url: url)
    delegate.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: URLRequest(url: url)) {
      redirected = $0
    }
    #expect(redirected == nil)
  }

  @Test func isTestProcessDetectsSwiftTestAndPackageTests() {
    #expect(HostCrashReporter.isTestProcess(
      environment: [:], processName: "TamokHostPackageTests", hasXCTestClass: false
    ))
    #expect(HostCrashReporter.isTestProcess(
      environment: [:], processName: "swiftpm-testing-helper", hasXCTestClass: false
    ))
    #expect(HostCrashReporter.isTestProcess(environment: [:], processName: "xctest", hasXCTestClass: false))
    #expect(HostCrashReporter.isTestProcess(environment: [:], processName: "tamok-host", hasXCTestClass: true))
    #expect(!HostCrashReporter.isTestProcess(environment: [:], processName: "tamok-host", hasXCTestClass: false))
  }
}

private actor RequestBox {
  private var items: [URLRequest] = []

  func append(_ request: URLRequest) {
    items.append(request)
  }

  func all() -> [URLRequest] {
    items
  }
}
