import Foundation

/// Authoritative catalog of coding-agent CLIs recognised across Tamok host, iPhone, and macOS Workspace.
///
/// The first six entries (`claude`, `codex`, `opencode`, `gemini`, `pi`, `kimi`) have deep structured adapters
/// (hooks, transcripts, and rich status). All 31 entries receive canonical naming, process detection,
/// live terminal streaming, OSC 7501 status, and interactive control across every terminal backend.
public nonisolated enum AgentCatalog {
  public struct Descriptor: Equatable, Hashable, Identifiable, Sendable {
    /// Canonical wire identifier carried in `SessionSummary.agent`.
    public let id: String
    /// Human-readable display name shown in inbox rows, tabs, and headers.
    public let displayName: String
    /// Primary CLI executable name checked in `PATH` and process trees.
    public let binaryName: String
    /// Additional executable names, npm/python script names, or aliases that map to this agent.
    public let aliases: [String]
    /// True when Tamok ships a deep structured adapter (transcript/hook/API enricher) for this agent.
    public let hasRichAdapter: Bool

    public init(
      id: String,
      displayName: String,
      binaryName: String,
      aliases: [String] = [],
      hasRichAdapter: Bool = false
    ) {
      self.id = id
      self.displayName = displayName
      self.binaryName = binaryName
      self.aliases = aliases
      self.hasRichAdapter = hasRichAdapter
    }
  }

  /// All 31 recognised coding-agent CLIs.
  public static let all: [Descriptor] = [
    // Deep structured adapters (6)
    Descriptor(
      id: "claude",
      displayName: "Claude",
      binaryName: "claude",
      aliases: ["claude-code", "claude code"],
      hasRichAdapter: true
    ),
    Descriptor(id: "codex", displayName: "Codex", binaryName: "codex", hasRichAdapter: true),
    Descriptor(id: "opencode", displayName: "OpenCode", binaryName: "opencode", hasRichAdapter: true),
    Descriptor(
      id: "gemini",
      displayName: "Gemini",
      binaryName: "agy",
      aliases: ["gemini", "antigravity", "gemini-cli"],
      hasRichAdapter: true
    ),
    Descriptor(
      id: "pi",
      displayName: "Pi",
      binaryName: "pi",
      aliases: ["pi-coding-agent"],
      hasRichAdapter: true
    ),
    Descriptor(
      id: "kimi",
      displayName: "Kimi",
      binaryName: "kimi",
      aliases: ["kimi-code", "kimi code"],
      hasRichAdapter: true
    ),

    // Additional recognised coding-agent CLIs (25)
    Descriptor(id: "aider", displayName: "Aider", binaryName: "aider", aliases: ["aider-chat"]),
    Descriptor(id: "goose", displayName: "Goose", binaryName: "goose", aliases: ["goose-cli"]),
    Descriptor(id: "cline", displayName: "Cline", binaryName: "cline", aliases: ["cline-cli"]),
    Descriptor(id: "roo", displayName: "Roo Code", binaryName: "roo", aliases: ["roo-code", "roocode"]),
    Descriptor(id: "amp", displayName: "Amp", binaryName: "amp", aliases: ["sourcegraph-amp"]),
    Descriptor(id: "droid", displayName: "Factory Droid", binaryName: "droid", aliases: ["factory-droid"]),
    Descriptor(id: "cursor-agent", displayName: "Cursor Agent", binaryName: "cursor-agent", aliases: ["cursor"]),
    Descriptor(id: "copilot", displayName: "GitHub Copilot", binaryName: "copilot", aliases: ["github-copilot"]),
    Descriptor(id: "kiro", displayName: "Kiro", binaryName: "kiro-cli", aliases: ["kiro"]),
    Descriptor(id: "qwen", displayName: "Qwen Code", binaryName: "qwen", aliases: ["qwen-code"]),
    Descriptor(id: "vibe", displayName: "Mistral Vibe", binaryName: "vibe", aliases: ["mistral-vibe"]),
    Descriptor(id: "crush", displayName: "Charm Crush", binaryName: "crush", aliases: ["charm-crush"]),
    Descriptor(id: "kilocode", displayName: "Kilo Code", binaryName: "kilocode", aliases: ["kilo", "kilo-code"]),
    Descriptor(id: "auggie", displayName: "Augment", binaryName: "auggie", aliases: ["augment"]),
    Descriptor(id: "cody", displayName: "Cody", binaryName: "cody", aliases: ["sourcegraph-cody"]),
    Descriptor(id: "openhands", displayName: "OpenHands", binaryName: "openhands", aliases: ["open-hands"]),
    Descriptor(id: "continue", displayName: "Continue", binaryName: "cn", aliases: ["continue", "continue-cli"]),
    Descriptor(id: "amazon-q", displayName: "Amazon Q", binaryName: "q", aliases: ["amazon-q", "q-cli"]),
    Descriptor(id: "windsurf", displayName: "Windsurf", binaryName: "windsurf", aliases: ["codeium"]),
    Descriptor(id: "junie", displayName: "Junie", binaryName: "junie", aliases: ["jetbrains-junie"]),
    Descriptor(id: "plandex", displayName: "Plandex", binaryName: "plandex"),
    Descriptor(id: "mentat", displayName: "Mentat", binaryName: "mentat"),
    Descriptor(id: "forge", displayName: "Forge Code", binaryName: "forge", aliases: ["forgecode"]),
    Descriptor(id: "grok", displayName: "Grok CLI", binaryName: "grok", aliases: ["grok-cli"]),
    Descriptor(id: "swe-agent", displayName: "SWE-agent", binaryName: "sweagent", aliases: ["swe-agent"]),
  ]

  /// Additional agents outside the six deep-enriched adapters.
  public static let extended: [Descriptor] = all.filter { !$0.hasRichAdapter }

  private static let byToken: [String: Descriptor] = {
    var table: [String: Descriptor] = [:]
    for entry in all {
      table[entry.id.lowercased()] = entry
      table[entry.binaryName.lowercased()] = entry
      table[entry.displayName.lowercased()] = entry
      for alias in entry.aliases {
        table[alias.lowercased()] = entry
      }
    }
    return table
  }()

  private static let byExecutable: [String: Descriptor] = {
    var table: [String: Descriptor] = [:]
    for entry in all where !entry.hasRichAdapter {
      table[entry.binaryName.lowercased()] = entry
      for alias in entry.aliases where !alias.contains(" ") {
        table[alias.lowercased()] = entry
      }
    }
    return table
  }()

  /// Looks up a recognised coding agent by canonical ID, binary name, alias, or display name.
  public static func lookup(program: String) -> Descriptor? {
    let key = program.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !key.isEmpty else { return nil }
    return byToken[key]
  }

  /// Recognises an extended (non-rich-adapter) coding agent from a process command line (`ps` output).
  /// Supports both native binaries and `node`/`bun`/`python`/`python3`/`uv` script invocations.
  public static func matchExtended(command: String) -> Descriptor? {
    let tokens = command.split(whereSeparator: \.isWhitespace).map(String.init)
    guard let first = tokens.first else { return nil }
    let exe = (first as NSString).lastPathComponent.lowercased()
    if let direct = byExecutable[exe], isInteractiveInvocation(direct, arguments: tokens) {
      return direct
    }
    if ["node", "bun", "python", "python3", "uv", "npx", "bunx"].contains(exe) {
      return matchScriptRunner(tokens: tokens)
    }
    return nil
  }

  private static func matchScriptRunner(tokens: [String]) -> Descriptor? {
    var index = 1
    while index < tokens.count, index < 6 {
      let token = tokens[index]
      if token.hasPrefix("-") {
        index += 1
        continue
      }
      if token == "run" || token == "x" {
        index += 1
        continue
      }
      let base = (token as NSString).lastPathComponent.lowercased()
      let stripped = base.hasSuffix(".js") ? String(base.dropLast(3))
        : base.hasSuffix(".mjs") ? String(base.dropLast(4))
        : base.hasSuffix(".py") ? String(base.dropLast(3))
        : base
      if let found = byExecutable[stripped], isInteractiveInvocation(found, arguments: Array(tokens[index...])) {
        return found
      }
      break
    }
    return nil
  }

  private static func isInteractiveInvocation(_ descriptor: Descriptor, arguments: [String]) -> Bool {
    let nonInteractive = Set(["-h", "--help", "-v", "--version", "version", "help"])
    if arguments.dropFirst().contains(where: { nonInteractive.contains($0) }) {
      return false
    }
    // Single-letter `q` (Amazon Q CLI) requires `chat` or no non-chat utility subcommand so generic `q` tools don't
    // match.
    if descriptor.id == "amazon-q" {
      guard arguments.count >= 2 else { return false }
      return arguments[1] == "chat"
    }
    return true
  }
}
