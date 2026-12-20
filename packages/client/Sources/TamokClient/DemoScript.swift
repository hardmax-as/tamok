import Foundation
import TamokProtocol

/// The demo host's sessions and transcripts. Fictional repos and paths only.
nonisolated struct DemoScript {
  static let everything: SessionCapabilities = [
    .readScreen, .readTranscript, .sendText, .sendKeys, .answerPermission, .park, .closeSession,
  ]

  /// Everything except native approvals (sources without a permission broker).
  static let readAndWrite: SessionCapabilities = [
    .readScreen, .readTranscript, .sendText, .sendKeys, .park, .closeSession,
  ]

  let sessions: [SessionSummary]
  let transcripts: [String: [TranscriptEntry]]

  init(now: Date) {
    func ago(_ seconds: TimeInterval) -> Date {
      now.addingTimeInterval(-seconds)
    }
    let sessions = [
      SessionSummary(
        id: "demo-auth", title: "Fix login redirect loop", agent: "claude", source: "zmx",
        cwd: "/Users/demo/dev/webshop", state: .needsYou(reason: .permission), statusSource: .hook,
        updatedAt: ago(40), repoRoot: "/Users/demo/dev/webshop", branch: "fix/login-redirect",
        preview: "# [Claude](https://example.invalid/claude) wants to run: **npm test** `-- --watch=false`",
        capabilities: Self.everything,
        pendingPermission: PermissionRequest(
          id: "perm-auth-1", kind: .toolUse, tool: "Bash", summary: "Run the test suite",
          detail: "npm test -- --watch=false", evidenceComplete: true, askedAt: ago(40)
        )
      ).withModel(SessionModel(name: "claude-opus-4-6", effort: "high", observedAt: now)),
      SessionSummary(
        id: "demo-cache", title: "Pick a cache backend", agent: "claude", source: "herdr",
        cwd: "/Users/demo/dev/api/.worktrees/cache", state: .needsYou(reason: .question), statusSource: .hook,
        updatedAt: ago(180), repoRoot: "/Users/demo/dev/api", branch: "feat/cache",
        preview: "Which cache backend should I use?", capabilities: Self.everything,
        pendingPermission: Self.cacheQuestion(askedAt: ago(180))
      ).withModel(SessionModel(name: "claude-sonnet-4-6", effort: "medium", observedAt: now)),
      SessionSummary(
        id: "demo-ci", title: "Move CI to the xcode-27 runner", agent: "codex", source: "zmx",
        cwd: "/Users/demo/dev/webshop", state: .failed, statusSource: .stateFile, updatedAt: ago(720),
        repoRoot: "/Users/demo/dev/webshop", branch: "ci/xcode-27",
        preview: "error: unable to find a destination matching iOS 27.2",
        capabilities: [.readScreen, .readTranscript, .sendText, .sendKeys, .park]
      ).withModel(SessionModel(name: "gpt-6-astra", effort: "high", observedAt: now)),
      SessionSummary(
        id: "demo-parser", title: "Refactor the config parser", agent: "codex", source: "zmx",
        cwd: "/Users/demo/dev/api", state: .working, statusSource: .heuristic, updatedAt: ago(60),
        repoRoot: "/Users/demo/dev/api", branch: "refactor/parser",
        preview: "Editing Sources/Config/Parser.swift", capabilities: Self.readAndWrite
      ).withModel(SessionModel(name: "gpt-6-astra", effort: "medium", observedAt: now)),
      SessionSummary(
        id: "demo-notes", title: "Write release notes", agent: "claude", source: "herdr",
        cwd: "/Users/demo/dev/docs", state: .idle, statusSource: .stateFile, updatedAt: ago(7200),
        repoRoot: "/Users/demo/dev/docs", branch: "main", preview: "Release notes are ready for review.",
        capabilities: [.readScreen, .readTranscript, .sendText, .sendKeys, .park]
      ).withModel(SessionModel(name: "claude-sonnet-4-6", observedAt: now)),
    ]
    self.sessions = sessions.map { Self.withRow($0, at: now, lastActivity: Self.lastActivity[$0.id].map(ago)) }
      .map { Self.withRepositoryAttachments(Self.withSubagents($0, now: now)) }
    transcripts = Self.transcripts(now: now)
  }

  /// As the real host: a session that takes messages and has a folder in a git repository can take an attachment into
  /// that folder.
  static func withRepositoryAttachments(_ session: SessionSummary) -> SessionSummary {
    var copy = session
    if let folder = copy.cwd, copy.repoRoot != nil, copy.capabilities.contains(.sendText) {
      copy.repositoryAttachmentTarget = .init(folder: folder, identity: copy.id)
    }
    return copy
  }

  // MARK: - Inbox rows (TAM-39, TAM-16, TAM-32)

  /// Seconds since each session last did something, as a host reads it from the transcript.
  static let lastActivity: [String: TimeInterval] = [
    "demo-auth": 40, "demo-cache": 180, "demo-ci": 720, "demo-parser": 5, "demo-notes": 7200,
  ]

  static let pullRequests: [String: PullRequestBadge] = [
    "demo-auth": ciBadge(128, state: .open, checks: .pending),
    "demo-ci": ciBadge(131, state: .open, checks: .failing),
    "demo-cache": ciBadge(132, state: .open, checks: .passing),
    "demo-parser": PullRequestBadge(number: 134, state: .draft, checks: .passing),
    "demo-notes": PullRequestBadge(number: 120, state: .merged, checks: .passing),
  ]

  static let workingLines: [String: String] = [
    "demo-parser": "$ `swift test --filter ConfigParserTests`",
  ]

  /// The row as the real host composes it: "awaiting permission · …" while a prompt waits, the tool line
  /// while working, nothing otherwise.
  static func withRow(_ session: SessionSummary, at now: Date, lastActivity: Date? = nil) -> SessionSummary {
    var row = session.inboxRow ?? InboxRow(pullRequest: pullRequests[session.id])
    row.lastActivityAt = lastActivity ?? now
    switch session.state {
    case .needsYou:
      let prefix = session.pendingPermission?.kind == .question ? "awaiting answer" : "awaiting permission"
      row.activityLine = session.pendingPermission.map { "\(prefix) · \($0.summary)" }
    case .working:
      row.activityLine = row.activityLine ?? workingLines[session.id] ?? session.preview
    case .idle, .done, .failed, .unknown:
      row.activityLine = nil
    }
    return session.withInboxRow(row)
  }

  /// The demo Mac for the connection pill: on battery, so the pill shows a level.
  static func hostStatus(at now: Date) -> HostStatus {
    HostStatus(
      hostName: "Demo host",
      power: HostPower(onACPower: false, batteryPercent: 82, charging: false),
      asOf: now
    )
  }

  private static func transcripts(now: Date) -> [String: [TranscriptEntry]] {
    func entry(
      _ id: String, _ role: TranscriptEntry.Role, _ text: String, tool: String? = nil, ago: TimeInterval
    ) -> TranscriptEntry {
      TranscriptEntry(id: id, role: role, text: text, toolName: tool, timestamp: now.addingTimeInterval(-ago))
    }
    return [
      "demo-auth": [
        entry("a1", .user, "The login page redirects back to itself after sign-in. Find and fix the loop.", ago: 600),
        entry("a2", .assistant, "I'll start with the redirect handling in the auth middleware.", ago: 590),
        entry("a3", .tool, "src/auth/redirect.ts (84 lines)", tool: "Read", ago: 585),
        entry("a4", .tool, "returnTo: 6 matches in 3 files", tool: "Grep", ago: 580),
        entry(
          "a5", .assistant,
          """
          Found it. When the session cookie is missing, `returnTo` falls back to the current path, \
          which is /login itself, so after sign-in the app sends you straight back to the login page. \
          I'll only accept same-origin return paths and fall back to /. \
          (Background: https://example.com/docs/open-redirects)
          """,
          ago: 560
        ),
        entry(
          "a6", .tool,
          """
          src/auth/redirect.ts
          -  const target = req.query.returnTo ?? req.path
          +  const target = safeReturnTo(req.query.returnTo) ?? "/"
          """,
          tool: "Edit", ago: 540
        ),
        entry("a6b", .tool, "src/auth/redirect.ts", tool: "Read", ago: 538),
        entry("a7", .assistant, "Now I'll run the test suite to confirm the fix.", ago: 45),
      ],
      "demo-cache": [
        entry("c1", .user, "Add caching for session lookups. Ask me before picking a backend.", ago: 900),
        entry("c2", .tool, "src/session/store.ts (132 lines)", tool: "Read", ago: 880),
        entry("c3", .assistant, "Session lookups hit Postgres on every request. Before I add a cache:", ago: 190),
      ],
      "demo-ci": [
        entry("i1", .user, "Move the CI workflow to the xcode-27 runner.", ago: 1800),
        entry("i2", .tool, "xcodebuild test -destination 'platform=iOS Simulator,OS=27.2'", tool: "Bash", ago: 760),
        entry(
          "i3", .assistant, "The run failed: the runner defaults to Xcode 27.1, which has no iOS 27.2 runtime.",
          ago: 720
        ),
      ],
      "demo-parser": parserTranscript(now: now),
      "demo-notes": notesTranscript(now: now),
    ]
  }

  /// The working Codex session: long enough to scroll, so "follow the bottom" can be seen (TAM-40).
  private static func parserTranscript(now: Date) -> [TranscriptEntry] {
    var count = 0
    func entry(
      _ role: TranscriptEntry.Role, _ text: String, tool: String? = nil, failedOutput: String? = nil
    ) -> TranscriptEntry {
      count += 1
      let timestamp = now.addingTimeInterval(-Double(900 - count * 60))
      var entry = TranscriptEntry(id: "p\(count)", role: role, text: text, toolName: tool, timestamp: timestamp)
      if let failedOutput {
        entry.toolResult = ToolResult(failed: true, endedAt: timestamp, output: failedOutput)
      }
      return entry
    }
    return [
      entry(.user, "Split the config parser into a lexer and a parser, and keep every public API working."),
      entry(.assistant, "I'll map the current parser first, then move tokenising into its own type."),
      entry(.tool, "Sources/Config/Parser.swift (412 lines)", tool: "Read"),
      entry(.tool, "Sources/Config/Value.swift (88 lines)", tool: "Read"),
      entry(.assistant, """
      The parser mixes three jobs: reading characters, building tokens and building values. \
      Splitting out a Lexer keeps the public `Config.parse(_:)` exactly as it is.
      """),
      entry(.tool, "Sources/Config/Lexer.swift (new, 160 lines)", tool: "Write"),
      entry(.tool, "swift build: Build complete", tool: "Bash"),
      entry(.assistant, "The lexer builds. Now I'll move the parser onto it, one grammar rule at a time."),
      entry(.tool, "Sources/Config/Parser.swift: tables and arrays use Lexer", tool: "Edit"),
      // Taller than the screen when expanded, as real test logs are (TAM-155).
      entry(.tool, "swift test: 38 passed, 3 failed", tool: "Bash", failedOutput: parserTestLog),
      entry(.assistant, """
      Three tests fail because the old parser accepted a trailing comma in inline tables. \
      I'll keep accepting it, so existing config files still load.
      """),
      entry(.tool, "Sources/Config/Parser.swift: allow a trailing comma", tool: "Edit"),
      entry(.assistant, "Running the whole suite again, then clippy-style warnings as errors."),
    ]
  }

  /// The release-notes session: a compaction summary and a queued message, as real transcripts have.
  private static func notesTranscript(now: Date) -> [TranscriptEntry] {
    func entry(
      _ id: String,
      _ role: TranscriptEntry.Role,
      _ text: String,
      kind: TranscriptEntry.Kind? = nil,
      ago: TimeInterval
    ) -> TranscriptEntry {
      TranscriptEntry(id: id, role: role, text: text, timestamp: now.addingTimeInterval(-ago), kind: kind)
    }
    return [
      entry(
        "n0", .system,
        "Summary: the user asked for release notes for 0.4; the changelog and merged PRs were collected.",
        kind: .compactionSummary, ago: 8000
      ),
      entry("n1", .user, "Draft release notes for 0.4.", ago: 7800),
      // Sent while the agent worked and read at its next step (TAM-184): an ordinary message once read.
      entry("n1q", .user, "Keep it under one page.", ago: 7600),
      // An image the agent made and a file it wrote, for the chat's previews (TAM-25, DemoHost+Attachments.swift).
      {
        var entry = TranscriptEntry(
          id: "n1s", role: .tool, text: "npx playwright screenshot http://localhost:4000/0.4 \(DemoFiles.heroPath)",
          toolName: "Bash", timestamp: now.addingTimeInterval(-7400)
        )
        entry.toolResult = ToolResult(
          failed: false,
          endedAt: now.addingTimeInterval(-7398),
          output: "Saved screenshot",
          imageIDs: [DemoFiles.toolImage]
        )
        return entry
      }(),
      entry("n1i", .assistant, "The release page now: ![Release page](\(DemoFiles.heroPath))", ago: 7300),
      entry(
        "n2",
        .assistant,
        "Release notes are ready for review in docs/RELEASE-0.4.md. See docs/release/proof.pdf.",
        ago: 7200
      ),
    ]
  }

  /// The scripted assistant answer to anything the user sends.
  /// What a working demo agent prints to its screen, one line per live tick (the live card, TAM-16).
  /// The reply the working demo agent streams (TAM-44), a sentence per live tick.
  static let streamingSentences = [
    "The lexer now owns tokenising, so the parser only sees tokens.",
    "Nested tables and environment overrides pass their tests.",
    "Next I am updating the three call sites in the CLI.",
    "The old entry point stays as a thin wrapper, so nothing outside the crate changes.",
    "Error messages keep their line and column, now taken from the token.",
    "I also added a test for an unknown key inside a nested table.",
    "Then clippy, and the public API stays as it was.",
  ]

  static let liveSteps = [
    "Reading src/config/parser.rs",
    "Running cargo test -p config",
    "test parse_nested_tables ... ok",
    "test parse_env_override ... ok",
    "test parse_unknown_key_is_an_error ... ok",
    "Updating 3 call sites in src/cli.rs",
    "Running cargo clippy -- -D warnings",
    "Checking tamok-config v0.4.0",
  ]

  static func reply(to text: String) -> String {
    let firstLine = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
    let quoted = WireLimits.truncate(firstLine, to: 60)
    return "Got it: \"\(quoted)\". I'll take care of that next and report back when it's done."
  }
}

extension DemoScript {
  private nonisolated static func cacheQuestion(askedAt: Date) -> PermissionRequest {
    PermissionRequest(
      id: "perm-cache-1", kind: .question, tool: "AskUserQuestion",
      summary: "Which cache backend should I use?",
      detail: "Session lookups hit the database on every request. Which backend should I add a cache for?",
      choices: ["Redis", "SQLite", "In-memory LRU"], evidenceComplete: true,
      question: .init(
        header: "Cache backend",
        text: "Which cache backend should I use?",
        descriptions: [
          "Share cached values across processes.",
          "Persist entries on disk.",
          "Keep recent entries in this process.",
        ]
      ),
      askedAt: askedAt
    )
  }

  /// The parser session's failing test run: the expanded tool group is longer than one screen (TAM-155).
  private nonisolated static let parserTestLog = (
    [
      "Building for debugging...",
      "[1/9] Compiling Config Lexer.swift",
      "[2/9] Compiling Config Parser.swift",
      "Build complete! (4.12s)",
      "Test Suite 'All tests' started",
    ]
      + (1 ... 38).map { "Test Case 'ParserTests.testRule\($0)' passed (0.00\($0 % 10) seconds)" }
      + [
        "Test Case 'ParserTests.testInlineTableTrailingComma' failed",
        "  ParserTests.swift:88: expected value, found '}'",
        "Test Case 'ParserTests.testNestedInlineTable' failed",
        "  ParserTests.swift:104: expected value, found '}'",
        "Test Case 'ParserTests.testArrayOfTablesComma' failed",
        "  ParserTests.swift:131: expected value, found ']'",
        "Executed 41 tests, with 3 failures (0 unexpected) in 0.214 seconds",
      ]
  ).joined(separator: "\n")
}
