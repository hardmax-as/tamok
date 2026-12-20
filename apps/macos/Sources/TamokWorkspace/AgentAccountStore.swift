import Foundation
import Observation
import TamokClient
import TamokProtocol

/// Providers supporting per-terminal isolated multi-account switching without modifying global user config.
nonisolated enum AgentAccountProvider: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
  case claude
  case codex
  case gemini

  var id: String {
    rawValue
  }

  var displayName: String {
    switch self {
    case .claude: "Claude"
    case .codex: "Codex"
    case .gemini: "Gemini"
    }
  }

  var environmentVariable: String {
    switch self {
    case .claude: "CLAUDE_CONFIG_DIR"
    case .codex: "CODEX_HOME"
    case .gemini: "GEMINI_CLI_HOME"
    }
  }

  var defaultDirectoryHint: String {
    switch self {
    case .claude: "~/.claude"
    case .codex: "~/.codex"
    case .gemini: "~/.gemini"
    }
  }

  var mark: AgentIdentity.Mark {
    switch self {
    case .claude: .claude
    case .codex: .codex
    case .gemini: .gemini
    }
  }

  init?(quickAgent: QuickAgentKind) {
    switch quickAgent {
    case .claude: self = .claude
    case .codex: self = .codex
    case .gemini: self = .gemini
    case .opencode, .pi: return nil
    }
  }

  init?(startAgent: StartAgent) {
    switch startAgent {
    case .claude: self = .claude
    case .codex: self = .codex
    case .opencode, .pi: return nil
    }
  }

  init?(programID: String) {
    switch programID.lowercased() {
    case "claude": self = .claude
    case "codex": self = .codex
    case "gemini", "agy": self = .gemini
    default: return nil
    }
  }
}

/// One user-configured named account profile pointing to an isolated config directory.
nonisolated struct AgentAccountProfile: Identifiable, Codable, Equatable, Hashable, Sendable {
  let id: UUID
  let provider: AgentAccountProvider
  let name: String
  let configDirectory: String

  init(id: UUID = UUID(), provider: AgentAccountProvider, name: String, configDirectory: String) {
    self.id = id
    self.provider = provider
    self.name = name
    self.configDirectory = configDirectory
  }

  /// Validates and normalizes an absolute directory path without resolving symlinks or touching the filesystem.
  static func validatedDirectory(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.utf8.count <= 1024,
          !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    else { return nil }
    let expanded = (trimmed as NSString).expandingTildeInPath
    guard expanded.hasPrefix("/"), expanded != "/" else { return nil }
    return expanded
  }

  static func sanitizedName(_ raw: String) -> String? {
    let single = raw.unicodeScalars
      .filter { $0.value >= 0x20 && $0.value != 0x7F }
    let text = String(String.UnicodeScalarView(single))
      .split(whereSeparator: \.isWhitespace)
      .joined(separator: " ")
    let clipped = String(text.prefix(40))
    return clipped.isEmpty ? nil : clipped
  }
}

/// Persists optional named account profiles and the active launch account per provider.
///
/// The implicit `"Default"` account (`selectedProfile == nil`) leaves the user's global `~/.claude`,
/// `~/.codex`, and `~/.gemini` untouched. Selecting a named profile scopes its environment variable
/// strictly to newly launched child terminals.
@Observable
final class AgentAccountStore {
  static let shared = AgentAccountStore()
  static let profilesKey = "workspace.agentAccounts.profiles"
  static let selectedKey = "workspace.agentAccounts.selected"

  private let defaults: UserDefaults
  private(set) var profiles: [AgentAccountProfile]
  private(set) var selectedIDs: [String: String]

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    if let data = defaults.data(forKey: Self.profilesKey),
       let decoded = try? JSONDecoder().decode([AgentAccountProfile].self, from: data)
    {
      profiles = decoded
    } else {
      profiles = []
    }
    selectedIDs = defaults.dictionary(forKey: Self.selectedKey) as? [String: String] ?? [:]
  }

  func profiles(for provider: AgentAccountProvider) -> [AgentAccountProfile] {
    profiles.filter { $0.provider == provider }
  }

  func selectedProfile(for provider: AgentAccountProvider) -> AgentAccountProfile? {
    guard let raw = selectedIDs[provider.rawValue], let id = UUID(uuidString: raw) else { return nil }
    return profiles.first { $0.id == id && $0.provider == provider }
  }

  func select(_ profile: AgentAccountProfile?, for provider: AgentAccountProvider) {
    if let profile, profile.provider == provider, profiles.contains(profile) {
      selectedIDs[provider.rawValue] = profile.id.uuidString
    } else {
      selectedIDs.removeValue(forKey: provider.rawValue)
    }
    save()
  }

  @discardableResult
  func add(provider: AgentAccountProvider, name: String, configDirectory: String) -> AgentAccountProfile? {
    guard let cleanName = AgentAccountProfile.sanitizedName(name),
          let validDir = AgentAccountProfile.validatedDirectory(configDirectory)
    else { return nil }
    let profile = AgentAccountProfile(provider: provider, name: cleanName, configDirectory: validDir)
    profiles.append(profile)
    save()
    return profile
  }

  func remove(id: UUID) {
    guard let existing = profiles.first(where: { $0.id == id }) else { return }
    profiles.removeAll { $0.id == id }
    if selectedIDs[existing.provider.rawValue] == id.uuidString {
      selectedIDs.removeValue(forKey: existing.provider.rawValue)
    }
    save()
  }

  /// Returns a POSIX-safe `exec env <VAR>=<dir> <exe> ...` script when a named non-default account is active,
  /// or `nil` when the default account is active.
  func scopedLaunchScript(
    executablePath: String,
    provider: AgentAccountProvider,
    arguments: [String] = []
  ) -> String? {
    guard let active = selectedProfile(for: provider) else { return nil }
    return Self.scopedLaunchScript(
      executablePath: executablePath,
      profile: active,
      arguments: arguments
    )
  }

  nonisolated static func scopedLaunchScript(
    executablePath: String,
    profile: AgentAccountProfile,
    arguments: [String] = []
  ) -> String? {
    guard executablePath.hasPrefix("/"), !executablePath.contains("\u{0}"),
          let validDir = AgentAccountProfile.validatedDirectory(profile.configDirectory)
    else { return nil }
    var parts = [
      "exec env",
      "\(profile.provider.environmentVariable)=\(LocalModelLauncher.shellQuoted(validDir))",
      LocalModelLauncher.shellQuoted(executablePath),
    ]
    for argument in arguments {
      guard !argument.contains("\u{0}"), !argument.contains("\n"), !argument.contains("\r") else { return nil }
      parts.append(LocalModelLauncher.shellQuoted(argument))
    }
    return parts.joined(separator: " ")
  }

  private func save() {
    if let data = try? JSONEncoder().encode(profiles) {
      defaults.set(data, forKey: Self.profilesKey)
    }
    defaults.set(selectedIDs, forKey: Self.selectedKey)
  }
}
