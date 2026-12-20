import Foundation
import TamokProtocol
import Testing

/// Shared privacy-first crash telemetry scrubber & DSN tests across iOS, macOS Workspace, and `tamok-host` (TAM-257).
@Suite(.timeLimit(.minutes(5)))
struct CrashScrubbingTests {
  @Test func sentryDSNValidatesHTTPSAndRedactsCredentials() throws {
    #expect(SentryDSN(rawValue: "") == nil)
    #expect(SentryDSN(rawValue: "   ") == nil)
    #expect(SentryDSN(rawValue: "http://pub@o1.ingest.de.sentry.io/42") == nil)
    #expect(SentryDSN(rawValue: "https://o1.ingest.de.sentry.io/42") == nil)
    #expect(SentryDSN(rawValue: "https://pub@o1.ingest.de.sentry.io/notanumber") == nil)
    #expect(SentryDSN(rawValue: "https://pub@o1.ingest.de.sentry.io/") == nil)

    let standard = try #require(SentryDSN(rawValue: "  https://pub123@o99.ingest.de.sentry.io/456789 \n"))
    #expect(standard.rawValue == "https://pub123@o99.ingest.de.sentry.io/456789")
    #expect(standard.dsn == standard.rawValue)
    #expect(standard.publicKey == "pub123")
    #expect(standard.envelopeURL.absoluteString == "https://o99.ingest.de.sentry.io/api/456789/envelope/")
    #expect(standard.description == "<redacted-dsn>")
    #expect(!standard.description.contains("pub123"))
    #expect(
      standard.authHeader(client: "tamok-host/1.0")
        == "Sentry sentry_version=7, sentry_key=pub123, sentry_client=tamok-host/1.0"
    )

    let prefixed = try #require(SentryDSN(rawValue: "https://key42@sentry.example.com:8443/sub/987"))
    #expect(prefixed.envelopeURL.absoluteString == "https://sentry.example.com:8443/sub/api/987/envelope/")
  }

  @Test func scrubTextRedactsPathsURLsEmailsIPsTokensAndControlChars() {
    let raw = [
      "Failed opening file:///Users/alice/secret/repo.txt /Users/alice/dev/repo/main.swift",
      "and ~/Library/Keychains/login.keychain /home/bob/work /private/tmp/sock",
      "author alice@example.com via https://my-mac.tail1234.ts.net:47800/v1/ws wss://box.ts.net/ws",
      "tailnet host-a.tail99.ts.net peer 100.64.12.34:47800 fd7a:115c:a1e0::1234 ::1",
      "Authorization: Bearer abcdef1234567890 sk-secret123456 lin_api_abc1234567 ghp_1234567890abcdef",
      "gho_abcdef123456 github_pat_abcdef123456 sntrys_abcdef1234567890 xoxb-1234567890",
      "token=supersecret123 password:my-password-value api_key=abc12345",
      "digest deadbeef0123456789abcdef0123456789abcdef\u{0007}\tkeep\nline",
    ].joined(separator: " | ")

    let scrubbed = CrashScrubbing.scrubText(raw, maxLength: 2048)
    for forbidden in [
      "file:///Users/alice", "/Users/alice", "~/Library", "/home/bob", "/private/tmp",
      "alice@example.com", "my-mac.tail1234.ts.net", "box.ts.net", "host-a.tail99.ts.net",
      "100.64.12.34", "fd7a:115c:a1e0::1234", "abcdef1234567890", "sk-secret123456",
      "lin_api_abc1234567", "ghp_1234567890abcdef", "gho_abcdef123456", "github_pat_abcdef123456",
      "sntrys_abcdef1234567890", "xoxb-1234567890", "supersecret123", "my-password-value",
      "abc12345", "deadbeef0123456789abcdef0123456789abcdef", "\u{0007}",
    ] {
      #expect(!scrubbed.contains(forbidden), "leaked sensitive value: \(forbidden)")
    }
    #expect(scrubbed.contains("<path>"))
    #expect(scrubbed.contains("<url>"))
    #expect(scrubbed.contains("<email>"))
    #expect(scrubbed.contains("<ip>"))
    #expect(scrubbed.contains("<redacted>"))
    #expect(scrubbed.contains("\tkeep\nline"))

    let capped = CrashScrubbing.scrubText(String(repeating: "z", count: 100), maxLength: 16)
    #expect(capped.count == 16)
  }

  @Test func scrubPathRedactsPrivatePathsWithSpacesAndPreservesSystemPaths() {
    #expect(CrashScrubbing.scrubPath("/Users/alice/My Project/App.swift") == "<path>")
    #expect(CrashScrubbing.scrubPath("file:///Users/alice/My Project/App.swift") == "<path>")
    #expect(CrashScrubbing.scrubPath("~/Documents/Private Notes.txt") == "<path>")
    #expect(CrashScrubbing.scrubPath("/home/bob/work dir/main.swift") == "<path>")
    #expect(CrashScrubbing.scrubPath("/Applications/Tamok.app/Contents/MacOS/Tamok") == "<path>")
    #expect(
      CrashScrubbing.scrubPath("/System/Library/Frameworks/Foundation.framework/Foundation")
        == "/System/Library/Frameworks/Foundation.framework/Foundation"
    )
  }

  @Test func scrubDictionaryAndContextDropSensitiveKeysAndCapEntries() {
    let dict = CrashScrubbing.scrubDictionary([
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

    var large: [String: String] = [:]
    for index in 0 ..< 50 {
      large[String(format: "k%02d", index)] = "value-\(index)"
    }
    let capped = CrashScrubbing.scrubDictionary(large)
    #expect(capped.count == CrashScrubbing.maxDictionaryEntries)
    #expect(capped["k00"] != nil && capped["k31"] != nil && capped["k32"] == nil)

    let context = CrashScrubbing.scrubContext([
      "device": [
        "name": "Alice's MacBook Pro",
        "model": "Mac16,1",
        "memory_size": 16,
        "simulator": false,
      ],
      "user": ["email": "alice@example.com"],
      "app": [
        "note": "opened /Users/alice/repo",
        "nested": ["dropped": true],
      ],
    ])
    #expect(context["user"] == nil)
    #expect(context["device"]?["name"] == nil)
    #expect(context["device"]?["model"] as? String == "Mac16,1")
    #expect(context["device"]?["memory_size"] as? Int == 16)
    #expect(context["device"]?["simulator"] as? Bool == false)
    #expect(context["app"]?["note"] as? String == "opened <path>")
    #expect(context["app"]?["nested"] == nil)
  }

  @Test func breadcrumbsAndTestProcessDetection() {
    for category in [
      "console",
      "ui.click",
      "http",
      "xhr",
      "fetch",
      "network.event",
      "navigation",
      "touch",
      "user",
      "log",
    ] {
      #expect(CrashScrubbing.shouldDropBreadcrumb(category: category, type: nil))
      #expect(CrashScrubbing.shouldDropBreadcrumb(category: nil, type: category))
    }
    #expect(!CrashScrubbing.shouldDropBreadcrumb(category: "tamok.lifecycle", type: "default"))

    #expect(CrashScrubbing.isTestProcess(
      environment: ["XCTestConfigurationFilePath": "/tmp/x"], processName: "Tamok", hasXCTestClass: false
    ))
    #expect(CrashScrubbing.isTestProcess(
      environment: ["SWIFT_TESTING_ENABLED": "1"], processName: "Tamok", hasXCTestClass: false
    ))
    #expect(CrashScrubbing.isTestProcess(
      environment: ["TAMOK_DISABLE_CRASH_REPORTING": "true"], processName: "Tamok", hasXCTestClass: false
    ))
    #expect(CrashScrubbing.isTestProcess(
      environment: [:], processName: "TamokProtocolPackageTests", hasXCTestClass: false
    ))
    #expect(CrashScrubbing.isTestProcess(
      environment: [:], processName: "swiftpm-testing-helper", hasXCTestClass: false
    ))
    #expect(CrashScrubbing.isTestProcess(environment: [:], processName: "xctest", hasXCTestClass: false))
    #expect(CrashScrubbing.isTestProcess(environment: [:], processName: "Tamok", hasXCTestClass: true))
    #expect(!CrashScrubbing.isTestProcess(environment: [:], processName: "Tamok", hasXCTestClass: false))
  }

  @Test func scrubsExtendedSecretPatternsHeadersURIsAndQuotedPaths() {
    let raw = """
    {"token": "my-secret-json-val", "api_key": "abc987"}
    Authorization: Basic dXNlcjpwYXNzMTIz
    Cookie: session=abc; sid=xyz999
    aws=AKIA1234567890ABCDEF stripe=sk_live_51AbCdEfGhIjKlMnOp gitlab=glpat-1234567890abcd
    npm=npm_AbCdEf1234567890 hf=hf_AbCdEf1234567890 tailscale=tskey-auth-k1234567890
    jwt=eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c
    db=postgres://alice:hunter2@db.internal:5432/app cache=redis://:pw123@10.0.0.5:6379/0
    -----BEGIN RSA PRIVATE KEY-----
    MIIEowIBAAKCAQEAtokenDataHere
    -----END RSA PRIVATE KEY-----
    file="/Users/alice/My Secret Project/notes.md"
    """
    let scrubbed = CrashScrubbing.scrubText(raw, maxLength: 4096)
    for forbidden in [
      "my-secret-json-val", "abc987", "dXNlcjpwYXNzMTIz", "xyz999",
      "AKIA1234567890ABCDEF", "sk_live_51AbCdEfGhIjKlMnOp", "glpat-1234567890abcd",
      "npm_AbCdEf1234567890", "hf_AbCdEf1234567890", "tskey-auth-k1234567890",
      "eyJhbGciOiJIUzI1NiJ9", "hunter2", "pw123", "MIIEowIBAAKCAQEAtokenDataHere",
      "My Secret Project",
    ] {
      #expect(!scrubbed.contains(forbidden), "Leaked secret fragment: \(forbidden)")
    }
    #expect(scrubbed.contains("<redacted-pem>"))
    #expect(scrubbed.contains("<redacted-jwt>"))
    #expect(scrubbed.contains("\"<path>\""))
  }
}
