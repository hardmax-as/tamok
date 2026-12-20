import Foundation
import Sentry
@testable import TamokWorkspace
import Testing

/// Privacy-first Sentry crash reporting tests for Tamok Workspace (TAM-257): opt-in, off on a fresh install.
@Suite(.timeLimit(.minutes(5)))
struct WorkspaceCrashReportingTests {
  @Test func dsnValidatesHTTPSAndRedactsDescription() throws {
    #expect(WorkspaceCrashDSN(rawValue: "") == nil)
    #expect(WorkspaceCrashDSN(rawValue: "http://pub@o1.ingest.de.sentry.io/42") == nil)
    #expect(WorkspaceCrashDSN(rawValue: "https://o1.ingest.de.sentry.io/42") == nil)
    #expect(WorkspaceCrashDSN(rawValue: "https://pub@o1.ingest.de.sentry.io/bad") == nil)

    let dsn = try #require(WorkspaceCrashDSN(rawValue: "https://pub123@o99.ingest.de.sentry.io/456789"))
    #expect(dsn.description == "<redacted-dsn>")
    #expect(!dsn.description.contains("pub123"))
  }

  @Test func shouldStartEnforcesDSNFixturesDisposablePreferenceAndTestGuards() throws {
    let suite = "workspace-crash-tests-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let dsn = "https://pub123@o99.ingest.de.sentry.io/456789"
    let info: [String: Any] = ["TamokSentryDSN": dsn]
    defaults.set(true, forKey: WorkspaceCrashReporting.preferenceKey)

    #expect(WorkspaceCrashReporting.shouldStart(
      defaults: defaults, infoDictionary: [:], environment: [:], allowInTests: true
    ) == nil)
    #expect(WorkspaceCrashReporting.shouldStart(
      defaults: defaults, isFixtures: true, infoDictionary: info, environment: [:], allowInTests: true
    ) == nil)
    #expect(WorkspaceCrashReporting.shouldStart(
      defaults: defaults, isDisposable: true, infoDictionary: info, environment: [:], allowInTests: true
    ) == nil)
    #expect(WorkspaceCrashReporting.shouldStart(
      defaults: defaults, infoDictionary: info, environment: ["XCTestConfigurationFilePath": "/tmp/x"],
      allowInTests: false
    ) == nil)
    #expect(WorkspaceCrashReporting.shouldStart(
      defaults: defaults, infoDictionary: info, environment: [:], allowInTests: true
    )?.rawValue == dsn)

    defaults.set(false, forKey: WorkspaceCrashReporting.preferenceKey)
    #expect(WorkspaceCrashReporting.shouldStart(
      defaults: defaults, infoDictionary: info, environment: [:], allowInTests: true
    ) == nil)
  }

  @Test func freshInstallIsOffUntilTheUserTurnsCrashReportsOn() throws {
    let suite = "workspace-crash-consent-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let dsn = "https://pub123@o99.ingest.de.sentry.io/456789"
    let info: [String: Any] = ["TamokSentryDSN": dsn]

    // A configured release build on a fresh install sends nothing.
    #expect(defaults.object(forKey: WorkspaceCrashReporting.preferenceKey) == nil)
    #expect(!WorkspaceCrashReporting.isPreferenceEnabled(defaults: defaults))
    #expect(WorkspaceCrashReporting.shouldStart(
      defaults: defaults, infoDictionary: info, environment: [:], allowInTests: true
    ) == nil)

    // Only the explicit toggle turns it on, and turning it off again stops it.
    WorkspaceCrashReporting.setEnabled(true, defaults: defaults, isFixtures: true, infoDictionary: info)
    #expect(WorkspaceCrashReporting.isPreferenceEnabled(defaults: defaults))
    #expect(WorkspaceCrashReporting.shouldStart(
      defaults: defaults, infoDictionary: info, environment: [:], allowInTests: true
    )?.rawValue == dsn)
    WorkspaceCrashReporting.setEnabled(false, defaults: defaults, isFixtures: true, infoDictionary: info)
    #expect(!WorkspaceCrashReporting.isPreferenceEnabled(defaults: defaults))
    #expect(WorkspaceCrashReporting.shouldStart(
      defaults: defaults, infoDictionary: info, environment: [:], allowInTests: true
    ) == nil)
  }

  @Test func settingsCopyDescribesOptIn() {
    #expect(WorkspaceCrashReportingSettings.explanation.hasPrefix("Off by default."))
    #expect(WorkspaceCrashReportingSettings.explanation.contains("EU Sentry"))
  }

  @Test func optionsDisablePIILogsMetricsTracingAndSwizzling() throws {
    let dsn = try #require(WorkspaceCrashDSN(rawValue: "https://pub123@o99.ingest.de.sentry.io/456789"))
    let options = WorkspaceCrashReporting.makeOptions(dsn: dsn, isEnabledCheck: { true })

    #expect(options.dsn == dsn.rawValue)
    #expect(!options.sendDefaultPii)
    #expect(!options.enableLogs)
    #expect(!options.enableMetrics)
    #expect(options.maxBreadcrumbs == 20)
    #expect(!options.enableAutoBreadcrumbTracking)
    #expect(!options.enableNetworkBreadcrumbs)
    #expect(!options.enableSwizzling)
    #expect(!options.enableAutoSessionTracking)
    #expect(options.tracesSampleRate == nil)
  }

  @Test func beforeSendScrubsSecretsPathsURLsAndDropsWhenOptedOut() throws {
    let dsn = try #require(WorkspaceCrashDSN(rawValue: "https://pub123@o99.ingest.de.sentry.io/456789"))
    let options = WorkspaceCrashReporting.makeOptions(dsn: dsn, isEnabledCheck: { true })
    let beforeSend = try #require(options.beforeSend)

    let scrubbed = try #require(beforeSend(makeLeakyEvent()))
    #expect(scrubbed.user == nil && scrubbed.request == nil && scrubbed.extra == nil && scrubbed.serverName == nil)

    let combined = (scrubbed.message?.formatted ?? "") + "\n" + (scrubbed.exceptions?.first?.value ?? "")
    for forbidden in [
      "file:///Users/example", "/Users/example", "~/secret", "alice@example.com", "mac.tail1.ts.net", "100.64.1.2",
      "abcdef1234567890", "sk-abc123456789", "lin_api_secret1234", "ghp_1234567890ab", "sntrys_abcdef123456",
      "fd7a:115c:a1e0::9",
    ] {
      #expect(!combined.contains(forbidden), "leaked: \(forbidden)")
    }
    #expect(combined.contains("<email>"))
    #expect(scrubbed.tags?["session"] == nil && scrubbed.tags?["terminal"] == nil)
    #expect(scrubbed.tags?["tamok.view"] == "sidebar" && scrubbed.tags?["tamok.platform"] == "macos")
    #expect(scrubbed.context?["app"]?["device_app_hash"] == nil)
    #expect(scrubbed.context?["device"]?["name"] == nil)
    #expect(scrubbed.context?["device"]?["arch"] as? String == "arm64")
    #expect(scrubbed.context?["prompt"] == nil)
    #expect(scrubbed.exceptions?.first?.stacktrace?.frames.first?.package == "<path>")
    #expect(scrubbed.debugMeta?.first?.codeFile == "<path>")
    #expect(scrubbed.breadcrumbs?.count == 1)
    #expect(scrubbed.breadcrumbs?.first?.message == "opened <path>")
    #expect(scrubbed.breadcrumbs?.first?.data?["authorization"] == nil)

    let offOptions = WorkspaceCrashReporting.makeOptions(dsn: dsn, isEnabledCheck: { false })
    let offBeforeSend = try #require(offOptions.beforeSend)
    #expect(offBeforeSend(Event(level: .error)) == nil)
  }

  private func makeLeakyEvent() -> Event {
    let event = Event(level: .error)
    event.user = User(userId: "u1")
    event.request = SentryRequest()
    event.extra = ["command": "git push", "draft": "secret"]
    event.serverName = "jakob-mac"
    event.message = SentryMessage(
      formatted: "Error at file:///Users/example/secret/repo.txt /Users/example/repo ~/secret "
        + "alice@example.com wss://mac.tail1.ts.net/v1/ws 100.64.1.2 Bearer abcdef1234567890"
    )
    let frame = Frame()
    frame.fileName = "/Users/example/dev/Workspace.swift"
    frame.package = "/Users/example/dev/.build/TamokWorkspace"
    let exception = Exception(
      value: "sk-abc123456789 lin_api_secret1234 ghp_1234567890ab sntrys_abcdef123456 fd7a:115c:a1e0::9",
      type: "Crash"
    )
    exception.stacktrace = SentryStacktrace(frames: [frame], registers: [:])
    event.exceptions = [exception]
    let userImage = DebugMeta()
    userImage.codeFile = "/Users/example/Applications/Tamok Workspace.app/Contents/MacOS/TamokWorkspace"
    event.debugMeta = [userImage]
    event.tags = ["session": "s1", "terminal": "raw", "tamok.view": "sidebar"]
    event.context = [
      "app": ["device_app_hash": "hash", "app_version": "2.0"],
      "device": ["name": "Jakob's MacBook Pro", "arch": "arm64"],
      "prompt": ["text": "secret"],
    ]

    let consoleCrumb = Breadcrumb(level: .info, category: "console")
    consoleCrumb.message = "user typed secret"
    let lifecycleCrumb = Breadcrumb(level: .info, category: "tamok.lifecycle")
    lifecycleCrumb.message = "opened /Users/example/project"
    lifecycleCrumb.setData(value: "Bearer secret", key: "authorization")
    lifecycleCrumb.setData(value: "boot", key: "phase")
    event.breadcrumbs = [consoleCrumb, lifecycleCrumb]
    return event
  }

  @Test func setEnabledRespectsFixturesAndDisposableGuardsAndTestProcessDetection() throws {
    let suite = "workspace-crash-toggle-" + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let info: [String: Any] = ["TamokSentryDSN": "https://pub123@o99.ingest.de.sentry.io/456789"]
    WorkspaceCrashReporting.setEnabled(
      true,
      defaults: defaults,
      isFixtures: true,
      infoDictionary: info,
      environment: [:]
    )
    #expect(defaults.bool(forKey: WorkspaceCrashReporting.preferenceKey))
    #expect(WorkspaceCrashReporting.shouldStart(
      defaults: defaults, isFixtures: true, infoDictionary: info, environment: [:], allowInTests: true
    ) == nil)
    WorkspaceCrashReporting.setEnabled(
      true, defaults: defaults, isDisposable: true, infoDictionary: info, environment: [:]
    )
    #expect(WorkspaceCrashReporting.shouldStart(
      defaults: defaults, isDisposable: true, infoDictionary: info, environment: [:], allowInTests: true
    ) == nil)

    #expect(WorkspaceCrashReporting.isTestProcess(
      environment: [:], processName: "TamokWorkspacePackageTests", hasXCTestClass: false
    ))
    #expect(WorkspaceCrashReporting.isTestProcess(
      environment: [:], processName: "swiftpm-testing-helper", hasXCTestClass: false
    ))
    #expect(WorkspaceCrashReporting.isTestProcess(
      environment: [:], processName: "TamokWorkspace", hasXCTestClass: true
    ))
    #expect(!WorkspaceCrashReporting.isTestProcess(
      environment: [:], processName: "TamokWorkspace", hasXCTestClass: false
    ))
  }
}
