import Foundation
import TamokProtocol
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Minimal scrubbed crash/error event sent by `tamok-host` when crash reporting is configured and enabled.
public struct HostCrashEvent: Equatable, Sendable {
  public var eventID: String
  public var timestamp: Date
  public var level: String
  public var exceptionType: String
  public var exceptionValue: String
  public var release: String
  public var tags: [String: String]
  public var context: [String: String]

  public init(
    eventID: String = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased(),
    timestamp: Date = Date(),
    level: String = "error",
    exceptionType: String,
    exceptionValue: String,
    release: String = "tamok-host@\(HostInfo.version)",
    tags: [String: String] = [:],
    context: [String: String] = [:]
  ) {
    self.eventID = eventID
    self.timestamp = timestamp
    self.level = level
    self.exceptionType = exceptionType
    self.exceptionValue = exceptionValue
    self.release = release
    self.tags = tags
    self.context = context
  }
}

/// Cross-platform (macOS + Linux) zero-dependency Sentry envelope reporter for `tamok-host`.
/// Strictly no-op when no HTTPS DSN is configured, when disabled in config/env, in `--fixtures`, or in test runs.
public actor HostCrashReporter {
  public typealias Transport = @Sendable (URLRequest) async throws -> Int

  /// Empty in source control; release builds may inject a DSN via env or build configuration.
  public static let buildTimeDSN = ""
  /// Hard cap on serialized Sentry envelope size so a malformed error can never stall or bloat egress.
  public static let maxEnvelopeBytes = CrashScrubbing.maxEnvelopeBytes

  public static var defaultHasXCTestClass: Bool {
    CrashScrubbing.defaultHasXCTestClass
  }

  public let dsn: HostSentryDSN?
  public private(set) var enabled: Bool
  private let transport: Transport

  public init(
    dsn: HostSentryDSN?,
    enabled: Bool,
    transport: @escaping Transport = HostCrashReporter.defaultTransport
  ) {
    self.dsn = dsn
    self.enabled = enabled && dsn != nil
    self.transport = transport
  }

  public static func isTestProcess(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    processName: String = ProcessInfo.processInfo.processName,
    hasXCTestClass: Bool = HostCrashReporter.defaultHasXCTestClass
  ) -> Bool {
    CrashScrubbing.isTestProcess(
      environment: environment,
      processName: processName,
      hasXCTestClass: hasXCTestClass
    )
  }

  public static func resolveDSN(environment: [String: String] = ProcessInfo.processInfo.environment) -> HostSentryDSN? {
    for candidate in [environment["TAMOK_SENTRY_DSN"], environment["SENTRY_DSN_HOST"], buildTimeDSN] {
      if let raw = candidate, let parsed = HostSentryDSN(rawValue: raw) {
        return parsed
      }
    }
    return nil
  }

  public static func configured(
    config: HostConfig,
    fixtures: Bool,
    environment: [String: String] = ProcessInfo.processInfo.environment,
    allowInTests: Bool = false,
    transport: @escaping Transport = HostCrashReporter.defaultTransport
  ) -> HostCrashReporter {
    guard !fixtures, config.crashReportingEnabled, allowInTests || !isTestProcess(environment: environment) else {
      return HostCrashReporter(dsn: nil, enabled: false, transport: transport)
    }
    let resolved = resolveDSN(environment: environment)
    return HostCrashReporter(dsn: resolved, enabled: resolved != nil, transport: transport)
  }

  public func setEnabled(_ value: Bool) {
    enabled = value && dsn != nil
  }

  /// Builds a scrubbed Sentry v7 event envelope, or returns `nil` if reporting is off/unconfigured
  /// or if the serialized payload exceeds `maxBytes`.
  public func buildEnvelopeRequest(
    for event: HostCrashEvent, maxBytes: Int = HostCrashReporter.maxEnvelopeBytes
  ) throws -> URLRequest? {
    guard enabled, let dsn else { return nil }
    let cleanTags = HostCrashScrubber.scrubDictionary(event.tags)
    let cleanContext = HostCrashScrubber.scrubDictionary(event.context)
    var body = try Self.serializeEnvelope(dsn: dsn, event: event, tags: cleanTags, context: cleanContext)
    if body.count > maxBytes, !cleanTags.isEmpty || !cleanContext.isEmpty {
      body = try Self.serializeEnvelope(dsn: dsn, event: event, tags: [:], context: [:])
    }
    guard body.count <= maxBytes else { return nil }
    var request = URLRequest(url: dsn.envelopeURL, timeoutInterval: 3)
    request.httpMethod = "POST"
    request.setValue("application/x-sentry-envelope", forHTTPHeaderField: "Content-Type")
    request.setValue(dsn.authHeader(client: "tamok-host/\(HostInfo.version)"), forHTTPHeaderField: "X-Sentry-Auth")
    request.httpBody = body
    return request
  }

  private static func serializeEnvelope(
    dsn: HostSentryDSN,
    event: HostCrashEvent,
    tags: [String: String],
    context: [String: String]
  ) throws -> Data {
    let cleanType = HostCrashScrubber.scrubString(event.exceptionType, maxLength: 128)
    let cleanValue = HostCrashScrubber.scrubString(event.exceptionValue, maxLength: 512)
    let iso = ISO8601DateFormatter().string(from: event.timestamp)

    let header: [String: Any] = [
      "event_id": event.eventID,
      "sent_at": iso,
      "dsn": dsn.dsn,
    ]
    let itemHeader: [String: Any] = [
      "type": "event",
      "content_type": "application/json",
    ]
    var payload: [String: Any] = [
      "event_id": event.eventID,
      "timestamp": event.timestamp.timeIntervalSince1970,
      "level": event.level,
      "platform": "swift",
      "release": HostCrashScrubber.scrubString(event.release, maxLength: 64),
      "exception": [
        "values": [
          [
            "type": cleanType.isEmpty ? "Error" : cleanType,
            "value": cleanValue,
          ],
        ],
      ],
      "tags": tags,
    ]
    if !context.isEmpty {
      payload["contexts"] = ["tamok": context]
    }
    let lines = try [header, itemHeader, payload].map { object -> String in
      let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
      guard let text = String(bytes: data, encoding: .utf8) else {
        throw URLError(.cannotDecodeContentData)
      }
      return text
    }
    return Data((lines.joined(separator: "\n") + "\n").utf8)
  }

  /// Sends one scrubbed error envelope if configured and enabled. Never throws or blocks long.
  @discardableResult
  public func captureError(
    _ error: any Error,
    component: String,
    level: String = "error",
    tags: [String: String] = [:]
  ) async -> Bool {
    guard enabled, dsn != nil else { return false }
    var mergedTags = tags
    mergedTags["tamok.component"] = component
    mergedTags["tamok.protocol"] = "v\(HostInfo.protocolVersion)"
    #if os(Linux)
      mergedTags["tamok.platform"] = "linux"
    #else
      mergedTags["tamok.platform"] = "macos"
    #endif
    let event = HostCrashEvent(
      level: level,
      exceptionType: String(describing: type(of: error)),
      exceptionValue: String(describing: error),
      tags: mergedTags
    )
    guard let request = try? buildEnvelopeRequest(for: event) else { return false }
    do {
      let status = try await transport(request)
      return (200 ..< 300).contains(status)
    } catch {
      return false
    }
  }

  static func makeDefaultSessionConfiguration() -> URLSessionConfiguration {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 3
    configuration.timeoutIntervalForResource = 5
    configuration.httpShouldSetCookies = false
    configuration.httpCookieAcceptPolicy = .never
    configuration.httpCookieStorage = nil
    configuration.urlCache = nil
    configuration.urlCredentialStorage = nil
    return configuration
  }

  public static func defaultTransport(_ request: URLRequest) async throws -> Int {
    let delegate = HostCrashNoRedirectDelegate()
    let session = URLSession(configuration: makeDefaultSessionConfiguration(), delegate: delegate, delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    let (_, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse else { return 0 }
    return http.statusCode
  }
}

final class HostCrashNoRedirectDelegate: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _: URLSession,
    task _: URLSessionTask,
    willPerformHTTPRedirection _: HTTPURLResponse,
    newRequest _: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}
