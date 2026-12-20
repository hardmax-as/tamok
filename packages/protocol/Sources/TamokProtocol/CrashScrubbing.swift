import Foundation

/// Validated HTTPS Sentry DSN shared across iOS, macOS Workspace, and `tamok-host` (TAM-257).
/// Empty or non-HTTPS values are rejected so local/fork builds stay offline; `description` never logs credentials.
public struct SentryDSN: Equatable, Sendable, CustomStringConvertible {
  public let rawValue: String
  public let publicKey: String
  public let envelopeURL: URL

  public var dsn: String {
    rawValue
  }

  public var description: String {
    "<redacted-dsn>"
  }

  public init?(rawValue raw: String) {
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
    rawValue = trimmed
    publicKey = key
    envelopeURL = url
  }

  public func authHeader(client: String) -> String {
    "Sentry sentry_version=7, sentry_key=\(publicKey), sentry_client=\(client)"
  }
}

/// Pure, privacy-first crash telemetry scrubber shared across iOS, macOS Workspace, and `tamok-host` (TAM-257).
/// Strips filesystem paths, URLs, Tailscale domains, IP addresses, emails, bearer tokens, API keys, and any
/// key or breadcrumb category that could carry session, transcript, terminal, draft, or credential text.
public enum CrashScrubbing {
  private struct Rule {
    let regex: NSRegularExpression
    let replacement: String
  }

  private struct RuleSpec {
    let pattern: String
    let options: NSRegularExpression.Options
    let replacement: String
  }

  public static let maxTagEntries = 32
  public static let maxDictionaryEntries = 32
  public static let maxEnvelopeBytes = 16 * 1024

  #if canImport(ObjectiveC)
    public static var defaultHasXCTestClass: Bool {
      NSClassFromString("XCTestCase") != nil
    }
  #else
    public static let defaultHasXCTestClass = false
  #endif

  private static let rules: [Rule] = {
    let tokenPattern = #"\b(?:sk-(?:live|test|proj)?[A-Za-z0-9_-]{8,}|rk_(?:live|test)_[A-Za-z0-9]{10,}|"#
      + #"sk_(?:live|test)_[A-Za-z0-9]{10,}|lin_api_[A-Za-z0-9_-]{8,}|"#
      + #"gh[pousr]_[A-Za-z0-9_]{8,}|github_pat_[A-Za-z0-9_]{8,}|glpat-[A-Za-z0-9_-]{10,}|"#
      + #"npm_[A-Za-z0-9]{10,}|hf_[A-Za-z0-9]{10,}|tskey-[A-Za-z0-9_-]{10,}|"#
      + #"AKIA[0-9A-Z]{16}|ASIA[0-9A-Z]{16}|"#
      + #"sntrys_[A-Za-z0-9._~+/=-]{8,}|xox[baprs]-[A-Za-z0-9-]{8,}|AIza[A-Za-z0-9_-]{20,})\b"#
    let quotedPathPattern = #"\"(?:/Users|/home|/private|/var|/tmp|/Volumes|/opt|/Applications)/[^\"\r\n]+\""#
    let pathPattern = #"(?:(?<=^)|(?<=[\s\"'(=:,\[{]))"#
      + #"(?:/Users|/home|/private|/var|/tmp|/Volumes|/opt|/Applications)/[^\s\"'<>:,;)\]]+"#
    let specs: [RuleSpec] = [
      RuleSpec(
        pattern: #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----"#,
        options: [],
        replacement: "<redacted-pem>"
      ),
      RuleSpec(
        pattern: #"\b(Authorization)\s*:\s*(Basic|Digest|Token)\s+[^\r\n]+"#,
        options: [.caseInsensitive],
        replacement: "$1: $2 <redacted>"
      ),
      RuleSpec(
        pattern: #"\b(Cookie|Set-Cookie)\s*:\s*[^\r\n]+"#,
        options: [.caseInsensitive],
        replacement: "$1: <redacted>"
      ),
      RuleSpec(
        pattern: #"\bBearer\s+[A-Za-z0-9._~+/=-]{8,}"#,
        options: [.caseInsensitive],
        replacement: "Bearer <redacted>"
      ),
      RuleSpec(
        pattern: #"\beyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b"#,
        options: [],
        replacement: "<redacted-jwt>"
      ),
      RuleSpec(pattern: tokenPattern, options: [], replacement: "<redacted>"),
      RuleSpec(
        pattern: #"\"(token|secret|password|passwd|api[_-]?key|authorization|cookie|"#
          + #"access[_-]?token|refresh[_-]?token|client[_-]?secret)\"\s*:\s*\"[^\"\r\n]*\""#,
        options: [.caseInsensitive],
        replacement: "\"$1\":\"<redacted>\""
      ),
      RuleSpec(
        pattern: #"\b(token|secret|password|passwd|api[_-]?key|authorization|cookie)\s*([:=])\s*[^\s,;\"'&]+"#,
        options: [.caseInsensitive],
        replacement: "$1$2<redacted>"
      ),
      RuleSpec(pattern: #"\bfile://[^\s\"'<>()]+"#, options: [.caseInsensitive], replacement: "<path>"),
      RuleSpec(
        pattern: #"\b(?:https?|wss?|postgres(?:ql)?|redis|rediss|mysql|mariadb|"#
          + #"mongodb(?:\+srv)?|amqps?)://[^\s\"'<>()]+"#,
        options: [.caseInsensitive],
        replacement: "<url>"
      ),
      RuleSpec(
        pattern: #"\b[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?(?:\.[A-Za-z0-9-]{1,63})*\.ts\.net(?::\d{1,5})?\b"#,
        options: [.caseInsensitive],
        replacement: "<url>"
      ),
      RuleSpec(pattern: #"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b"#, options: [], replacement: "<email>"),
      RuleSpec(pattern: #"(?<!0x)\b[0-9a-fA-F]{32,}\b"#, options: [], replacement: "<redacted>"),
      RuleSpec(
        pattern: #"\b(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)(?::\d{1,5})?\b"#,
        options: [],
        replacement: "<ip>"
      ),
      RuleSpec(
        pattern: #"(?<![A-Za-z0-9:])(?:[0-9a-fA-F]{1,4}:){1,6}[0-9a-fA-F]{1,4}::"#
          + #"(?:[0-9a-fA-F]{1,4}(?::[0-9a-fA-F]{1,4})*)?(?![A-Za-z0-9:])"#,
        options: [],
        replacement: "<ip>"
      ),
      RuleSpec(
        pattern: #"(?<![A-Za-z0-9:])(?:[0-9a-fA-F]{1,4})?::(?:[0-9a-fA-F]{1,4}:){0,5}[0-9a-fA-F]{1,4}(?![A-Za-z0-9:])"#,
        options: [],
        replacement: "<ip>"
      ),
      RuleSpec(
        pattern: #"(?<![A-Za-z0-9:])(?:[0-9a-fA-F]{1,4}:){3,7}[0-9a-fA-F]{1,4}(?![A-Za-z0-9:])"#,
        options: [],
        replacement: "<ip>"
      ),
      RuleSpec(pattern: quotedPathPattern, options: [], replacement: "\"<path>\""),
      RuleSpec(pattern: pathPattern, options: [], replacement: "<path>"),
      RuleSpec(pattern: #"(?:(?<=^)|(?<=[\s\"'(=:,\[{]))~(?:/[^\s\"'<>:,;)\]]+)+"#, options: [], replacement: "<path>"),
    ]
    return specs.compactMap { spec in
      guard let regex = try? NSRegularExpression(pattern: spec.pattern, options: spec.options) else { return nil }
      return Rule(regex: regex, replacement: spec.replacement)
    }
  }()

  private static let sensitiveKeyFragments: [String] = [
    "transcript", "terminal", "prompt", "draft", "command", "stdin", "stdout", "stderr",
    "screen", "cookie", "authorization", "auth", "token", "secret", "password", "passwd",
    "apikey", "api_key", "bearer", "session", "cwd", "path", "hostname", "host",
    "device_app_hash", "device_name", "user", "email", "ip_address", "url", "query",
    "body", "header", "payload", "input", "output",
  ]

  private static let disallowedBreadcrumbPrefixes: [String] = [
    "console", "ui.", "http", "xhr", "fetch", "network", "navigation", "touch", "user", "log",
  ]

  private static let disallowedBreadcrumbExact: Set<String> = [
    "ui", "console", "http", "xhr", "fetch", "network", "navigation", "touch", "user", "log",
  ]

  private static let privatePathPrefixes: [String] = [
    "/users/", "/home/", "/private/", "/var/", "/tmp/", "/volumes/", "/opt/", "/applications/", "~/", "file://",
  ]

  public static func isSensitiveKey(_ key: String) -> Bool {
    let lowered = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return sensitiveKeyFragments.contains { lowered.contains($0) }
  }

  public static func isSensitiveContextKey(section: String, key: String) -> Bool {
    if isSensitiveKey(key) {
      return true
    }
    let loweredSection = section.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let loweredKey = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return loweredSection == "device" && loweredKey == "name"
  }

  public static func shouldDropBreadcrumb(category: String?, type: String?) -> Bool {
    for candidate in [category, type] {
      guard let raw = candidate?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
        continue
      }
      if disallowedBreadcrumbExact.contains(raw)
        || disallowedBreadcrumbPrefixes.contains(where: { raw.hasPrefix($0) })
      {
        return true
      }
    }
    return false
  }

  public static func scrubText(_ text: String, maxLength: Int = 512) -> String {
    var result = text
    for rule in rules {
      let range = NSRange(result.startIndex ..< result.endIndex, in: result)
      result = rule.regex.stringByReplacingMatches(
        in: result,
        options: [],
        range: range,
        withTemplate: rule.replacement
      )
    }
    let filtered = result.unicodeScalars.filter { scalar in
      scalar == "\n" || scalar == "\t" || !CharacterSet.controlCharacters.contains(scalar)
    }
    return String(String(String.UnicodeScalarView(filtered)).prefix(maxLength))
  }

  /// Scrubs a dedicated filesystem path field (`frame.fileName`, `frame.package`, `debugMeta.codeFile`),
  /// handling spaces inside user/local paths cleanly while preserving system paths.
  public static func scrubPath(_ path: String, maxLength: Int = 200) -> String {
    let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
    let lowered = trimmed.lowercased()
    if privatePathPrefixes.contains(where: { lowered.hasPrefix($0) }) {
      return "<path>"
    }
    return scrubText(trimmed, maxLength: maxLength)
  }

  public static func scrubDictionary(
    _ values: [String: String], maxEntries: Int = maxDictionaryEntries
  ) -> [String: String] {
    var clean: [String: String] = [:]
    for key in values.keys.sorted() {
      guard clean.count < maxEntries else { break }
      guard !key.isEmpty, !isSensitiveKey(key), let value = values[key] else { continue }
      let scrubbed = scrubText(value, maxLength: 160)
      if !scrubbed.isEmpty {
        clean[String(key.prefix(64))] = scrubbed
      }
    }
    return clean
  }

  public static func scrubContext(_ context: [String: [String: Any]]) -> [String: [String: Any]] {
    var clean: [String: [String: Any]] = [:]
    for (section, values) in context {
      guard !isSensitiveKey(section) else { continue }
      var sectionClean: [String: Any] = [:]
      for (key, value) in values {
        guard !isSensitiveContextKey(section: section, key: key) else { continue }
        if let string = value as? String {
          sectionClean[key] = scrubText(string, maxLength: 160)
        } else if value is Bool || value is Int || value is Double || value is NSNumber {
          sectionClean[key] = value
        }
      }
      if !sectionClean.isEmpty {
        clean[section] = sectionClean
      }
    }
    return clean
  }

  public static func isTestProcess(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    processName: String = ProcessInfo.processInfo.processName,
    hasXCTestClass: Bool = CrashScrubbing.defaultHasXCTestClass
  ) -> Bool {
    environment["XCTestConfigurationFilePath"] != nil
      || environment["XCTestSessionIdentifier"] != nil
      || environment["SWIFT_TESTING_ENABLED"] != nil
      || ["1", "true", "yes"].contains(environment["TAMOK_DISABLE_CRASH_REPORTING"]?.lowercased() ?? "")
      || processName.hasSuffix("PackageTests")
      || processName == "xctest"
      || processName == "swiftpm-testing-helper"
      || hasXCTestClass
  }
}
