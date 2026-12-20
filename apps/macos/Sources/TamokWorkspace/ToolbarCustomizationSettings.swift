import Foundation
import Observation
import SwiftUI
import TamokClient
import TamokProtocol

/// Coding agents offered in the top-bar Quick Agent Launcher strip.
nonisolated enum QuickAgentKind: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
  case claude
  case codex
  case gemini
  case opencode
  case pi

  var id: String {
    rawValue
  }

  var displayName: String {
    switch self {
    case .claude: "Claude Code"
    case .codex: "Codex"
    case .gemini: "Gemini"
    case .opencode: "OpenCode"
    case .pi: "Pi"
    }
  }

  var shortName: String {
    switch self {
    case .claude: "Claude"
    case .codex: "Codex"
    case .gemini: "Gemini"
    case .opencode: "OpenCode"
    case .pi: "Pi"
    }
  }

  /// CLI executable name looked up in the user's configured agent directories.
  var binaryName: String {
    switch self {
    case .claude: "claude"
    case .codex: "codex"
    case .gemini: "agy"
    case .opencode: "opencode"
    case .pi: "pi"
    }
  }

  var mark: AgentIdentity.Mark {
    switch self {
    case .claude: .claude
    case .codex: .codex
    case .gemini: .gemini
    case .opencode: .opencode
    case .pi: .pi
    }
  }

  var startAgent: StartAgent? {
    switch self {
    case .claude: .claude
    case .codex: .codex
    case .gemini: nil
    case .opencode: .opencode
    case .pi: .pi
    }
  }

  var shortcutDigit: Character {
    switch self {
    case .claude: "1"
    case .codex: "2"
    case .gemini: "3"
    case .opencode: "4"
    case .pi: "5"
    }
  }

  var shortcutLabel: String {
    "⌥⌘\(shortcutDigit)"
  }
}

/// Persisted visibility preferences for top-bar Repo Stats, Quick Agent Launchers, and Sidebar Filter.
@Observable
final class ToolbarCustomizationSettings {
  static let showRepoStatsKey = "workspace.toolbar.showRepoStats"
  static let showQuickAgentLaunchersKey = "workspace.toolbar.showQuickAgentLaunchers"
  static let showSidebarWorktreeFilterKey = "workspace.sidebar.showWorktreeFilter"
  static let showBroadcastButtonKey = "workspace.toolbar.showBroadcastButton"
  static let hiddenQuickAgentsKey = "workspace.toolbar.hiddenQuickAgents"

  private static var sharedStores: [ObjectIdentifier: ToolbarCustomizationSettings] = [:]

  /// Returns a shared toolbar settings instance keyed by `defaults` so disposable workspaces stay isolated.
  static func shared(for defaults: UserDefaults = .standard) -> ToolbarCustomizationSettings {
    let key = ObjectIdentifier(defaults)
    if let existing = sharedStores[key] {
      return existing
    }
    let created = ToolbarCustomizationSettings(defaults: defaults)
    sharedStores[key] = created
    return created
  }

  static var shared: ToolbarCustomizationSettings {
    shared(for: .standard)
  }

  private let defaults: UserDefaults?

  var showRepoStats: Bool {
    didSet { defaults?.set(showRepoStats, forKey: Self.showRepoStatsKey) }
  }

  var showQuickAgentLaunchers: Bool {
    didSet { defaults?.set(showQuickAgentLaunchers, forKey: Self.showQuickAgentLaunchersKey) }
  }

  var showSidebarWorktreeFilter: Bool {
    didSet { defaults?.set(showSidebarWorktreeFilter, forKey: Self.showSidebarWorktreeFilterKey) }
  }

  var showBroadcastButton: Bool {
    didSet { defaults?.set(showBroadcastButton, forKey: Self.showBroadcastButtonKey) }
  }

  var hiddenQuickAgents: Set<QuickAgentKind> {
    didSet {
      let encoded = hiddenQuickAgents.map(\.rawValue).sorted()
      defaults?.set(encoded, forKey: Self.hiddenQuickAgentsKey)
    }
  }

  init(defaults: UserDefaults? = nil) {
    self.defaults = defaults
    showRepoStats = defaults?.object(forKey: Self.showRepoStatsKey) as? Bool ?? true
    showQuickAgentLaunchers = defaults?.object(forKey: Self.showQuickAgentLaunchersKey) as? Bool ?? true
    showSidebarWorktreeFilter = defaults?.object(forKey: Self.showSidebarWorktreeFilterKey) as? Bool ?? true
    showBroadcastButton = defaults?.object(forKey: Self.showBroadcastButtonKey) as? Bool ?? true
    let storedHidden = defaults?.stringArray(forKey: Self.hiddenQuickAgentsKey) ?? []
    hiddenQuickAgents = Set(storedHidden.compactMap(QuickAgentKind.init(rawValue:)))
  }

  func isAgentVisible(_ kind: QuickAgentKind) -> Bool {
    !hiddenQuickAgents.contains(kind)
  }

  func setAgentVisible(_ kind: QuickAgentKind, visible: Bool) {
    if visible {
      hiddenQuickAgents.remove(kind)
    } else {
      hiddenQuickAgents.insert(kind)
    }
  }

  var isDefault: Bool {
    showRepoStats && showQuickAgentLaunchers && showSidebarWorktreeFilter && showBroadcastButton
      && hiddenQuickAgents.isEmpty
  }

  func resetDefaults() {
    showRepoStats = true
    showQuickAgentLaunchers = true
    showSidebarWorktreeFilter = true
    showBroadcastButton = true
    hiddenQuickAgents = []
  }
}
