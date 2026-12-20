import Foundation
import Sentry
import Synchronization
import TamokProtocol

/// Privacy-first Sentry crash reporting for the Tamok iOS app (TAM-257). Opt-in: off until the user turns it on in
/// Settings (consent under GDPR Art. 6(1)(a) and ekomloven § 3-15). Strictly no-op without a build-time HTTPS DSN, on
/// simulators, in test runs, or while the preference is off.
nonisolated enum CrashReporting {
  static let preferenceKey = "crashReportingEnabled"

  private struct State {
    var started = false
    /// Set from the stored preference at launch and on every toggle; off until then.
    var runtimeEnabled = false
  }

  private static let state = Mutex(State())

  #if targetEnvironment(simulator)
    static let defaultIsSimulator = true
  #else
    static let defaultIsSimulator = false
  #endif

  static func configuredDSN(
    infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> CrashSentryDSN? {
    for candidate in [infoDictionary?["TamokSentryDSN"] as? String, environment["SENTRY_DSN_IOS"]] {
      if let raw = candidate, let parsed = CrashSentryDSN(rawValue: raw) {
        return parsed
      }
    }
    return nil
  }

  static var isConfigured: Bool {
    configuredDSN() != nil
  }

  static var defaultHasXCTestClass: Bool {
    CrashScrubbing.defaultHasXCTestClass
  }

  static func isTestProcess(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    processName: String = ProcessInfo.processInfo.processName,
    hasXCTestClass: Bool = CrashReporting.defaultHasXCTestClass
  ) -> Bool {
    CrashScrubbing.isTestProcess(
      environment: environment,
      processName: processName,
      hasXCTestClass: hasXCTestClass
    )
  }

  /// Off on a fresh install; only an explicit `true` from the Settings toggle turns reporting on.
  static func isPreferenceEnabled(defaults: UserDefaults = .standard) -> Bool {
    defaults.object(forKey: preferenceKey) as? Bool ?? false
  }

  static func isRuntimeEnabled() -> Bool {
    state.withLock(\.runtimeEnabled)
  }

  static func shouldStart(
    defaults: UserDefaults = .standard,
    infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    isSimulator: Bool = defaultIsSimulator,
    allowInTests: Bool = false
  ) -> CrashSentryDSN? {
    guard !isSimulator,
          allowInTests || !isTestProcess(environment: environment),
          isPreferenceEnabled(defaults: defaults)
    else { return nil }
    return configuredDSN(infoDictionary: infoDictionary, environment: environment)
  }

  @discardableResult
  static func startIfEnabled(
    defaults: UserDefaults = .standard,
    infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    isSimulator: Bool = defaultIsSimulator
  ) -> Bool {
    let pref = isPreferenceEnabled(defaults: defaults)
    guard let dsn = shouldStart(
      defaults: defaults, infoDictionary: infoDictionary, environment: environment, isSimulator: isSimulator
    ) else {
      state.withLock { $0.runtimeEnabled = pref }
      return false
    }
    let needsStart = state.withLock { state -> Bool in
      state.runtimeEnabled = true
      guard !state.started else { return false }
      state.started = true
      return true
    }
    guard needsStart else { return true }
    let options = makeOptions(dsn: dsn)
    SentrySDK.start(options: options)
    return true
  }

  static func setEnabled(
    _ enabled: Bool,
    defaults: UserDefaults = .standard,
    infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    isSimulator: Bool = defaultIsSimulator
  ) {
    defaults.set(enabled, forKey: preferenceKey)
    if enabled {
      state.withLock { $0.runtimeEnabled = true }
      _ = startIfEnabled(
        defaults: defaults, infoDictionary: infoDictionary, environment: environment, isSimulator: isSimulator
      )
    } else {
      let shouldClose = state.withLock { state -> Bool in
        state.runtimeEnabled = false
        let wasStarted = state.started
        state.started = false
        return wasStarted
      }
      if shouldClose {
        SentrySDK.close()
      }
    }
  }

  static func makeOptions(
    dsn: CrashSentryDSN,
    isEnabledCheck: @escaping @Sendable () -> Bool = CrashReporting.isRuntimeEnabled
  ) -> Options {
    let options = Options()
    options.dsn = dsn.rawValue
    options.sendDefaultPii = false
    options.attachScreenshot = false
    options.attachViewHierarchy = false
    options.enableLogs = false
    options.enableMetrics = false
    options.maxBreadcrumbs = 20
    options.enableAutoBreadcrumbTracking = false
    options.enableNetworkBreadcrumbs = false
    options.enableNetworkTracking = false
    options.enableCaptureFailedRequests = false
    options.enableAutoPerformanceTracing = false
    options.enableUIViewControllerTracing = false
    options.enableUserInteractionTracing = false
    options.enableFileIOTracing = false
    options.enableCoreDataTracing = false
    options.enableDataSwizzling = false
    options.enableFileManagerSwizzling = false
    options.enableSwizzling = false
    options.enableAutoSessionTracking = false
    options.tracesSampleRate = nil
    options.configureProfiling = nil
    options.attachStacktrace = true
    options.attachAllThreads = false
    options.sendClientReports = false
    options.sessionReplay.onErrorSampleRate = 0
    options.sessionReplay.sessionSampleRate = 0
    options.beforeSend = { event in
      guard isEnabledCheck() else { return nil }
      return scrubEvent(event)
    }
    options.beforeBreadcrumb = { breadcrumb in
      guard isEnabledCheck() else { return nil }
      return scrubBreadcrumb(breadcrumb)
    }
    return options
  }

  static func scrubEvent(_ event: Event) -> Event {
    event.user = nil
    event.request = nil
    event.extra = nil
    event.serverName = nil
    event.transaction = nil
    if let message = event.message {
      let clean = CrashScrubber.scrubString(message.formatted)
      event.message = SentryMessage(formatted: clean)
    }
    if let exceptions = event.exceptions {
      for exception in exceptions {
        if let type = exception.type {
          exception.type = CrashScrubber.scrubString(type, maxLength: 128)
        }
        if let value = exception.value {
          exception.value = CrashScrubber.scrubString(value)
        }
        scrubFrames(exception.stacktrace?.frames)
      }
    }
    if let threads = event.threads {
      for thread in threads {
        scrubFrames(thread.stacktrace?.frames)
      }
    }
    scrubDebugMeta(event.debugMeta)
    if let breadcrumbs = event.breadcrumbs {
      event.breadcrumbs = Array(breadcrumbs.compactMap(scrubBreadcrumb).suffix(20))
    }
    var tags = CrashScrubber.scrubTags(event.tags ?? [:])
    tags["tamok.platform"] = "ios"
    tags["tamok.protocol"] = "v\(ProtocolVersion.current)"
    event.tags = tags
    if let context = event.context {
      event.context = CrashScrubber.scrubContext(context)
    }
    return event
  }

  static func scrubBreadcrumb(_ breadcrumb: Breadcrumb) -> Breadcrumb? {
    guard !CrashScrubber.shouldDropBreadcrumb(category: breadcrumb.category, type: breadcrumb.type) else {
      return nil
    }
    if let message = breadcrumb.message {
      breadcrumb.message = CrashScrubber.scrubString(message, maxLength: 200)
    }
    if let data = breadcrumb.data {
      for (key, value) in data {
        if CrashScrubber.isSensitiveKey(key) {
          breadcrumb.setData(value: nil, key: key)
        } else if let string = value as? String {
          breadcrumb.setData(value: CrashScrubber.scrubString(string, maxLength: 160), key: key)
        } else if !(value is Bool || value is Int || value is Double || value is NSNumber) {
          breadcrumb.setData(value: nil, key: key)
        }
      }
    }
    return breadcrumb
  }

  private static func scrubFrames(_ frames: [Frame]?) {
    guard let frames else { return }
    for frame in frames {
      frame.vars = nil
      frame.preContext = nil
      frame.contextLine = nil
      frame.postContext = nil
      if let fileName = frame.fileName {
        frame.fileName = CrashScrubber.scrubPath(fileName, maxLength: 160)
      }
      if let package = frame.package {
        frame.package = CrashScrubber.scrubPath(package, maxLength: 160)
      }
    }
  }

  private static func scrubDebugMeta(_ images: [DebugMeta]?) {
    guard let images else { return }
    for image in images {
      if let codeFile = image.codeFile {
        image.codeFile = CrashScrubber.scrubPath(codeFile, maxLength: 200)
      }
    }
  }
}
