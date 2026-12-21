import Foundation
import TamokProtocol

/// Scripted sessions for `FixtureSource` (demo mode and tests). Content is invented.
public enum FixtureDemo {
  public struct Item: Sendable {
    public let session: SessionSummary
    public let transcript: [(TranscriptEntry.Role, String)]
    /// Plain screen text, when the session's prompt exists only on its screen (TAM-19).
    public var screen: String?
  }

  public static func auth(source: String, now: Date) -> Item {
    Item(
      session: SessionSummary(
        id: "auth",
        title: "Refactor auth middleware",
        agent: "claude",
        agentSessionID: "20000000-0000-4000-8000-000000000001",
        source: source,
        cwd: "/Users/demo/dev/shop",
        state: .working,
        statusSource: .hook,
        updatedAt: now.addingTimeInterval(-20),
        repoRoot: "/Users/demo/dev/shop",
        branch: "feat/auth",
        preview: "Updating the session cookie handling",
        capabilities: FixtureSource.allCapabilities.union(.readTerminalHistory)
      ).withSubagents(subagents(now: now))
        .withModel(SessionModel(name: "claude-opus-5-5", effort: "high", observedAt: now))
        .withInboxRow(InboxRow(pullRequest: PullRequestBadge(
          number: 30, state: .open, checks: .pending, url: "https://github.com/example/shop/pull/30"
        ))),
      transcript: [
        (.user, "Move the auth check into a middleware and add tests."),
        (.assistant, "I'll extract the check from the three route handlers into one middleware."),
        (.tool, "Edit src/middleware/auth.ts"),
        // The chat's previews (TAM-25): an image the agent made and a notes file, both in the fixture repo.
        (.tool, "npx playwright screenshot http://localhost:3000/login \(FixtureAttachments.imagePath)"),
        (.assistant, "The login page now: ![Login page](\(FixtureAttachments.imagePath)). Notes are in NOTES.md."),
        (.assistant, "Updating the session cookie handling"),
      ]
    )
  }

  public static func tests(source: String, now: Date) -> Item {
    Item(
      session: SessionSummary(
        id: "tests",
        title: "Fix flaky checkout test",
        agent: "claude",
        agentSessionID: "30000000-0000-4000-8000-000000000002",
        source: source,
        cwd: "/Users/demo/dev/shop",
        state: .needsYou(reason: .permission),
        statusSource: .hook,
        updatedAt: now.addingTimeInterval(-5),
        repoRoot: "/Users/demo/dev/shop",
        branch: "fix/checkout-flake",
        preview: "Run npm test -- checkout.spec.ts",
        capabilities: FixtureSource.allCapabilities,
        pendingPermission: PermissionRequest(
          id: "perm-1",
          kind: .toolUse,
          tool: "Bash",
          summary: "Run the checkout tests",
          detail: "npm test -- checkout.spec.ts",
          evidenceComplete: true, askedAt: now.addingTimeInterval(-5)
        )
      ),
      transcript: [
        (.user, "The checkout test fails about one run in five. Find out why."),
        (.assistant, "The test waits on a timer that is not mocked. I want to run it in isolation."),
      ]
    )
  }

  public static func docs(source: String, now: Date) -> Item {
    Item(
      session: SessionSummary(
        id: "docs",
        title: "Write API docs",
        agent: "codex",
        agentSessionID: "30000000-0000-4000-8000-000000000003",
        source: source,
        cwd: "/Users/demo/dev/api",
        state: .idle,
        statusSource: .stateFile,
        updatedAt: now.addingTimeInterval(-3600),
        repoRoot: "/Users/demo/dev/api",
        branch: "docs/openapi",
        preview: "Done. The OpenAPI file now documents every route.",
        capabilities: FixtureSource.allCapabilities.union(.readTerminalHistory)
      ).withModel(SessionModel(name: "gpt-6-astra", effort: "high", observedAt: now)),
      transcript: [
        (.user, "Document every route in openapi.yaml."),
        (.assistant, "Done. The OpenAPI file now documents every route."),
      ]
    )
  }

  /// A Codex approval that only its screen shows: no hook reports it, so the card comes from
  /// `ScreenDialog.parse` (TAM-19).
  public static func pick(source: String, now: Date) -> Item {
    Item(
      session: SessionSummary(
        id: "pick",
        title: "Run the core tests",
        agent: "codex",
        agentSessionID: "30000000-0000-4000-8000-000000000004",
        source: source,
        cwd: "/Users/demo/dev/engine",
        state: .needsYou(reason: .question),
        statusSource: .heuristic,
        updatedAt: now.addingTimeInterval(-30),
        repoRoot: "/Users/demo/dev/engine",
        branch: "fix/core",
        preview: "Would you like to run the following command?",
        capabilities: FixtureSource.allCapabilities
      ),
      transcript: [
        (.user, "Fix the failing core test."),
        (.assistant, "The fix is in. I want to run the core tests."),
      ],
      screen: """
      • Ran cargo build -p core
        └ Finished dev profile in 4.12s

        Would you like to run the following command?

        $ cargo test -p core

      › 1. Yes, proceed (y)
        2. Yes, and don't ask again for this command (a)
        3. No, and tell Codex what to do differently (esc)

        Press enter to confirm or esc to cancel
      """
    )
  }

  /// The deploy session's terminal. It is the scripted session that takes live typing (TAM-133).
  public static let deployTerminal = UUID(uuidString: "D0D0D0D0-0000-4000-8000-000000000001") ?? UUID()

  public static func deploy(source: String, now: Date) -> Item {
    Item(
      session: SessionSummary(
        id: "deploy",
        title: "Deploy preview environment",
        agent: "codex",
        agentSessionID: "30000000-0000-4000-8000-000000000005",
        source: source,
        cwd: "/Users/demo/dev/infra",
        state: .failed,
        statusSource: .programStatus,
        updatedAt: now.addingTimeInterval(-600),
        repoRoot: "/Users/demo/dev/infra",
        branch: "main",
        preview: "error: terraform apply failed (exit 1)",
        capabilities: FixtureSource.allCapabilities.union(.liveDraft)
      ).withTerminalInstance(FixtureDemo.deployTerminal),
      transcript: [
        (.user, "Deploy the preview environment"),
        (.tool, "terraform apply -auto-approve"),
        (.assistant, "The apply failed: the state lock is held by another run."),
      ]
    )
  }

  static func displayLines(_ session: SessionSummary, entries: [TranscriptEntry], styled: Bool) -> [String] {
    func sgr(_ code: String) -> String {
      styled ? "\u{1B}[\(code)m" : ""
    }
    var lines = ["\(sgr("1;36"))\(session.agent) · \(session.title)\(sgr("0"))", ""]
    for entry in entries.suffix(12) {
      let marker = switch entry.role {
      case .user: "\(sgr("1;32"))>\(sgr("0"))"
      case .assistant: "\(sgr("37"))⏺\(sgr("0"))"
      case .tool: "\(sgr("33"))⎿\(sgr("0"))"
      case .system: "\(sgr("31"))!\(sgr("0"))"
      }
      lines.append("\(marker) \(String(entry.text.prefix(76)))")
    }
    if let pending = session.pendingPermission {
      lines.append("")
      lines.append("\(sgr("1;33"))Allow \(pending.tool)? \(String(pending.detail.prefix(60)))\(sgr("0"))")
      lines.append("  1. Yes   2. No")
    }
    lines.append("")
    lines.append("\(sgr("2"))╭─ \(session.state == .working ? "working…" : "ready")\(sgr("0"))")
    return lines
  }

  /// The agent's input line as the real CLI draws it (`Fixtures/real/screens/*-input-*.txt`). A prompt replaces it.
  static func composerLines(_ session: SessionSummary, typed: String) -> [String] {
    guard session.pendingPermission == nil else { return typed.isEmpty ? [] : ["❯ " + typed] }
    let faint = "\u{1B}[2m"
    let reset = "\u{1B}[0m"
    let draft = typed.split(separator: "\n", omittingEmptySubsequences: false).joined(separator: "\r\n  ")
    switch session.agent {
    case "claude":
      let rule = String(repeating: "─", count: 80)
      return [rule, "❯\u{A0}" + draft, rule]
    case "codex":
      return ["", "› " + (typed.isEmpty ? "\(faint)Ask Codex to do anything\(reset)" : draft)]
    default:
      return typed.isEmpty ? [] : ["❯ " + draft]
    }
  }
}

extension SessionSummary {
  /// The session with this terminal instance (scripted sessions that take live typing, TAM-133).
  func withTerminalInstance(_ instance: UUID?) -> SessionSummary {
    var copy = self
    copy.terminalInstance = instance
    return copy
  }
}
