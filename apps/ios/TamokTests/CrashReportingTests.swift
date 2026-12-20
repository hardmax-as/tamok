import Foundation
import Sentry
@testable import Tamok
import Testing

/// Privacy-first Sentry crash reporting tests for iOS (TAM-257): opt-in (off on a fresh install), no-op without DSN,
/// strict SDK options, comprehensive `beforeSend` and `beforeBreadcrumb` PII/secret scrubbing, and immediate opt-out.
@Suite(.timeLimit(.minutes(5)))
struct CrashReportingTests {
  @Test func dsnValidatesHTTPSAndNeverPrintsCredentials() throws {
    #expect(CrashSentryDSN(rawValue: "") == nil)
    #expect(CrashSentryDSN(rawValue: "http://pub@o1.ingest.de.sentry.io/123") == nil)
    #expect(CrashSentryDSN(rawValue: "https://o1.ingest.de.sentry.io/123") == nil)
    #expect(CrashSentryDSN(rawValue: "https://pub@o1.ingest.de.sentry.io/abc") == nil)

    let dsn = try #require(CrashSentryDSN(rawValue: "https://pub123@o99.ingest.de.sentry.io/456789"))
    #expect(dsn.rawValue == "https://pub123@o99.ingest.de.sentry.io/456789")
    #expect(dsn.description == "<redacted-dsn>")
    #expect(!dsn.description.contains("pub123"))
  }

  @Test func shouldStartEnforcesDSNPreferenceSimulatorAndTestGuards() throws {
    let suite = "crash-reporting-tests-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let dsn = "https://pub123@o99.ingest.de.sentry.io/456789"
    let info: [String: Any] = ["TamokSentryDSN": dsn]
    defaults.set(true, forKey: CrashReporting.preferenceKey)

    #expect(CrashReporting.shouldStart(
      defaults: defaults, infoDictionary: [:], environment: [:], isSimulator: false, allowInTests: true
    ) == nil)
    #expect(CrashReporting.shouldStart(
      defaults: defaults, infoDictionary: info, environment: [:], isSimulator: true, allowInTests: true
    ) == nil)
    #expect(CrashReporting.shouldStart(
      defaults: defaults, infoDictionary: info, environment: ["XCTestConfigurationFilePath": "/tmp/t"],
      isSimulator: false, allowInTests: false
    ) == nil)
    #expect(CrashReporting.shouldStart(
      defaults: defaults, infoDictionary: info, environment: [:], isSimulator: false, allowInTests: true
    )?.rawValue == dsn)

    defaults.set(false, forKey: CrashReporting.preferenceKey)
    #expect(CrashReporting.shouldStart(
      defaults: defaults, infoDictionary: info, environment: [:], isSimulator: false, allowInTests: true
    ) == nil)
  }

  @Test func freshInstallIsOffUntilTheUserTurnsCrashReportsOn() throws {
    let suite = "crash-reporting-consent-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let dsn = "https://pub123@o99.ingest.de.sentry.io/456789"
    let info: [String: Any] = ["TamokSentryDSN": dsn]

    // A configured App Store build on a fresh install sends nothing.
    #expect(defaults.object(forKey: CrashReporting.preferenceKey) == nil)
    #expect(!CrashReporting.isPreferenceEnabled(defaults: defaults))
    #expect(CrashReporting.shouldStart(
      defaults: defaults, infoDictionary: info, environment: [:], isSimulator: false, allowInTests: true
    ) == nil)

    // Only the explicit toggle turns it on (the simulator guard keeps the SDK itself stopped here).
    CrashReporting.setEnabled(true, defaults: defaults, infoDictionary: info, environment: [:], isSimulator: true)
    #expect(CrashReporting.isPreferenceEnabled(defaults: defaults))
    #expect(CrashReporting.shouldStart(
      defaults: defaults, infoDictionary: info, environment: [:], isSimulator: false, allowInTests: true
    )?.rawValue == dsn)
    CrashReporting.setEnabled(false, defaults: defaults, infoDictionary: info, environment: [:], isSimulator: true)
    #expect(!CrashReporting.isPreferenceEnabled(defaults: defaults))
    #expect(CrashReporting.shouldStart(
      defaults: defaults, infoDictionary: info, environment: [:], isSimulator: false, allowInTests: true
    ) == nil)
  }

  @Test func settingsCopyDescribesOptIn() {
    #expect(CrashReportingSettingsRow.explanation.hasPrefix("Off by default."))
    #expect(CrashReportingSettingsRow.explanation.contains("EU Sentry"))
  }

  @Test func optionsDisableAllPIIAttachmentsTracingAndNoisyBreadcrumbs() throws {
    let dsn = try #require(CrashSentryDSN(rawValue: "https://pub123@o99.ingest.de.sentry.io/456789"))
    let options = CrashReporting.makeOptions(dsn: dsn, isEnabledCheck: { true })

    #expect(options.dsn == dsn.rawValue)
    #expect(!options.sendDefaultPii)
    #expect(!options.attachScreenshot)
    #expect(!options.attachViewHierarchy)
    #expect(!options.enableLogs)
    #expect(!options.enableMetrics)
    #expect(options.maxBreadcrumbs == 20)
    #expect(!options.enableAutoBreadcrumbTracking)
    #expect(!options.enableNetworkBreadcrumbs)
    #expect(!options.enableNetworkTracking)
    #expect(!options.enableCaptureFailedRequests)
    #expect(!options.enableAutoPerformanceTracing)
    #expect(!options.enableUIViewControllerTracing)
    #expect(!options.enableUserInteractionTracing)
    #expect(!options.enableSwizzling)
    #expect(!options.enableAutoSessionTracking)
    #expect(options.tracesSampleRate == nil)
    #expect(options.sessionReplay.onErrorSampleRate == 0)
    #expect(options.sessionReplay.sessionSampleRate == 0)
  }

  @Test func beforeSendScrubsEventAndDropsWhenUserOptsOut() throws {
    let dsn = try #require(CrashSentryDSN(rawValue: "https://pub123@o99.ingest.de.sentry.io/456789"))
    let options = CrashReporting.makeOptions(dsn: dsn, isEnabledCheck: { true })
    let beforeSend = try #require(options.beforeSend)

    let event = makeLeakyEvent()
    let scrubbed = try #require(beforeSend(event))

    #expect(scrubbed.user == nil && scrubbed.request == nil && scrubbed.extra == nil)
    #expect(scrubbed.serverName == nil && scrubbed.transaction == nil)

    let combined = try #require(scrubbed.message?.formatted) + "\n" + #require(scrubbed.exceptions?.first?.value)
    for forbidden in [
      "/Users/example", "file:///Users/example", "~/Library", "/home/alice", "/private/var",
      "user@example.com", "mac.tail123.ts.net", "100.64.5.6", "fd7a:115c:a1e0::1",
      "supersecretbearer", "sk-live12345678", "lin_api_abc123456",
      "ghp_1234567890ab", "gho_1234567890ab", "sntrys_1234567890",
    ] {
      #expect(!combined.contains(forbidden), "leaked sensitive value: \(forbidden)")
    }
    #expect(combined.contains("<path>") && combined.contains("<url>") && combined.contains("<email>"))
    #expect(combined.contains("<ip>") && combined.contains("<redacted>"))

    #expect(scrubbed.tags?["transcript"] == nil && scrubbed.tags?["prompt"] == nil)
    #expect(scrubbed.tags?["authorization"] == nil && scrubbed.tags?["tamok.safe"] == "ok at <path>")
    #expect(scrubbed.tags?["tamok.platform"] == "ios")

    #expect(scrubbed.context?["app"]?["device_app_hash"] == nil)
    #expect(scrubbed.context?["app"]?["app_version"] as? String == "1.0")
    #expect(scrubbed.context?["device"]?["name"] == nil, "personal device name must be stripped")
    #expect(scrubbed.context?["device"]?["model"] as? String == "iPhone17,1")
    #expect(scrubbed.context?["terminal"] == nil)

    let frame = scrubbed.exceptions?.first?.stacktrace?.frames.first
    #expect(frame?.vars == nil && frame?.contextLine == nil)
    #expect(frame?.fileName == "<path>" && frame?.package == "<path>")
    #expect(scrubbed.debugMeta?.first?.codeFile == "<path>")
    #expect(scrubbed.debugMeta?.last?.codeFile == "/System/Library/Frameworks/Foundation.framework/Foundation")

    #expect(scrubbed.breadcrumbs?.count == 1)
    #expect(scrubbed.breadcrumbs?.first?.category == "tamok.lifecycle")
    #expect(scrubbed.breadcrumbs?.first?.message == "opened <path>")
    #expect(scrubbed.breadcrumbs?.first?.data?["draft"] == nil)

    let disabledOptions = CrashReporting.makeOptions(dsn: dsn, isEnabledCheck: { false })
    let disabledBeforeSend = try #require(disabledOptions.beforeSend)
    #expect(disabledBeforeSend(makeLeakyEvent()) == nil)
  }

  @Test func beforeBreadcrumbDropsNoisyCategoriesAndScrubsAllowedOnes() throws {
    let dsn = try #require(CrashSentryDSN(rawValue: "https://pub123@o99.ingest.de.sentry.io/456789"))
    let options = CrashReporting.makeOptions(dsn: dsn, isEnabledCheck: { true })
    let beforeBreadcrumb = try #require(options.beforeBreadcrumb)

    for category in ["console", "ui.click", "http", "xhr", "navigation", "network"] {
      let crumb = Breadcrumb(level: .info, category: category)
      crumb.message = "clicked Send"
      #expect(beforeBreadcrumb(crumb) == nil)
    }

    let safe = Breadcrumb(level: .info, category: "tamok.state")
    safe.message = "reconnect failed https://box.ts.net/v1/ws token=secret123"
    safe.setData(value: "drop-me", key: "cookie")
    safe.setData(value: 2, key: "attempt")
    let kept = try #require(beforeBreadcrumb(safe))
    #expect(kept.message == "reconnect failed <url> token=<redacted>")
    #expect(kept.data?["cookie"] == nil)
    #expect(kept.data?["attempt"] as? Int == 2)
  }

  @Test func isTestProcessDetectsSwiftTestAndXCTestRunners() {
    #expect(CrashReporting.isTestProcess(environment: [:], processName: "TamokPackageTests", hasXCTestClass: false))
    #expect(CrashReporting.isTestProcess(
      environment: [:],
      processName: "swiftpm-testing-helper",
      hasXCTestClass: false
    ))
    #expect(CrashReporting.isTestProcess(environment: [:], processName: "Tamok", hasXCTestClass: true))
    #expect(!CrashReporting.isTestProcess(environment: [:], processName: "Tamok", hasXCTestClass: false))
  }

  private func makeLeakyEvent() -> Event {
    let event = Event(level: .error)
    event.user = User(userId: "user-123")
    event.request = SentryRequest()
    event.extra = ["stdin": "secret", "stdout": "output"]
    event.serverName = "devs-iphone"
    event.transaction = "/v1/ws"
    event.message = SentryMessage(
      formatted: "Err file:///Users/example/secret/repo.txt /Users/example/work ~/Library/x "
        + "/home/alice/a /private/var/b user@example.com https://mac.tail123.ts.net 100.64.5.6"
    )

    let frame = Frame()
    frame.fileName = "/Users/example/code/App.swift"
    frame.package = "/Users/example/DerivedData/Tamok.app/Tamok"
    frame.vars = ["token": "secret"]
    frame.contextLine = "let key = \"secret\""
    let exception = Exception(
      value: "fd7a:115c:a1e0::1 Bearer supersecretbearer sk-live12345678 "
        + "lin_api_abc123456 ghp_1234567890ab gho_1234567890ab sntrys_1234567890",
      type: "FatalError"
    )
    exception.stacktrace = SentryStacktrace(frames: [frame], registers: [:])
    event.exceptions = [exception]

    let userImage = DebugMeta()
    userImage.codeFile = "/Users/example/DerivedData/Tamok.app/Tamok"
    let systemImage = DebugMeta()
    systemImage.codeFile = "/System/Library/Frameworks/Foundation.framework/Foundation"
    event.debugMeta = [userImage, systemImage]

    event.tags = [
      "transcript": "hello world",
      "prompt": "fix this",
      "authorization": "Bearer xyz",
      "tamok.safe": "ok at /Users/example/repo",
    ]
    event.context = [
      "app": ["device_app_hash": "hash123", "app_version": "1.0"],
      "device": ["name": "Dev's iPhone", "model": "iPhone17,1"],
      "terminal": ["screen": "secret terminal output"],
    ]

    let dropped = Breadcrumb(level: .info, category: "console")
    dropped.message = "typed secret"
    let allowed = Breadcrumb(level: .info, category: "tamok.lifecycle")
    allowed.message = "opened /Users/example/file"
    allowed.setData(value: "my draft", key: "draft")
    allowed.setData(value: "launch", key: "step")
    event.breadcrumbs = [dropped, allowed]
    return event
  }
}
