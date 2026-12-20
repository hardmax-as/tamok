import Foundation
import Observation

/// Visual chrome style for the Workspace bottom status bar.
/// Defaults to `.hairlineFlat` (clean Zed/Ghostty/Xcode-style 26 pt bar with hairline dividers and hover-only fill).
nonisolated enum WorkspaceStatusBarStyle: String, CaseIterable, Identifiable, Sendable {
  case hairlineFlat
  case glassPills

  var id: String {
    rawValue
  }

  var title: String {
    switch self {
    case .hairlineFlat: "Hairline Flat"
    case .glassPills: "Frosted Pills"
    }
  }
}

/// Persisted visibility and style preferences for the Workspace bottom status bar.
@Observable
final class WorkspaceStatusBarSettings {
  static let showStatusBarKey = "workspace.statusBar.visible"
  static let showUsageLimitsKey = "workspace.statusBar.usageLimits"
  static let showKeepAwakeKey = "workspace.statusBar.keepAwake"
  static let showResourcesKey = "workspace.statusBar.resources"
  static let showListeningPortsKey = "workspace.statusBar.listeningPorts"
  static let showCLIToolsKey = "workspace.statusBar.cliTools"
  static let barStyleKey = "workspace.statusBar.style"
  static let showSidebarMemoryKey = "workspace.sidebar.memoryBadges"
  static let showTabMemoryKey = "workspace.tabs.memoryBadges"

  private static var sharedStores: [ObjectIdentifier: WorkspaceStatusBarSettings] = [:]

  /// Returns a shared settings instance for `defaults` so Settings and Workspace windows stay in sync.
  static func shared(for defaults: UserDefaults = .standard) -> WorkspaceStatusBarSettings {
    let key = ObjectIdentifier(defaults)
    if let existing = sharedStores[key] {
      return existing
    }
    let created = WorkspaceStatusBarSettings(defaults: defaults)
    sharedStores[key] = created
    return created
  }

  private let defaults: UserDefaults

  var showStatusBar: Bool {
    didSet { persist(showStatusBar, forKey: Self.showStatusBarKey) }
  }

  var showUsageLimits: Bool {
    didSet { persist(showUsageLimits, forKey: Self.showUsageLimitsKey) }
  }

  var showKeepAwake: Bool {
    didSet { persist(showKeepAwake, forKey: Self.showKeepAwakeKey) }
  }

  var showResources: Bool {
    didSet { persist(showResources, forKey: Self.showResourcesKey) }
  }

  var showListeningPorts: Bool {
    didSet { persist(showListeningPorts, forKey: Self.showListeningPortsKey) }
  }

  var showCLITools: Bool {
    didSet { persist(showCLITools, forKey: Self.showCLIToolsKey) }
  }

  var barStyle: WorkspaceStatusBarStyle {
    didSet { defaults.set(barStyle.rawValue, forKey: Self.barStyleKey) }
  }

  var showSidebarMemory: Bool {
    didSet { persist(showSidebarMemory, forKey: Self.showSidebarMemoryKey) }
  }

  var showTabMemory: Bool {
    didSet { persist(showTabMemory, forKey: Self.showTabMemoryKey) }
  }

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    showStatusBar = Self.readBool(defaults, key: Self.showStatusBarKey, defaultValue: true)
    showUsageLimits = Self.readBool(defaults, key: Self.showUsageLimitsKey, defaultValue: true)
    showKeepAwake = Self.readBool(defaults, key: Self.showKeepAwakeKey, defaultValue: true)
    showResources = Self.readBool(defaults, key: Self.showResourcesKey, defaultValue: true)
    showListeningPorts = Self.readBool(defaults, key: Self.showListeningPortsKey, defaultValue: true)
    showCLITools = Self.readBool(defaults, key: Self.showCLIToolsKey, defaultValue: true)
    barStyle = defaults.string(forKey: Self.barStyleKey).flatMap(WorkspaceStatusBarStyle.init(rawValue:))
      ?? .hairlineFlat
    showSidebarMemory = Self.readBool(defaults, key: Self.showSidebarMemoryKey, defaultValue: false)
    showTabMemory = Self.readBool(defaults, key: Self.showTabMemoryKey, defaultValue: false)
  }

  /// Whether the bottom status bar toggles and chrome style match defaults (excludes Memory Usage Badges).
  var isStatusBarDefault: Bool {
    showStatusBar && showUsageLimits && showKeepAwake && showResources && showListeningPorts && showCLITools
      && barStyle == .hairlineFlat
  }

  var isDefault: Bool {
    isStatusBarDefault && !showSidebarMemory && !showTabMemory
  }

  var hasAnyPillEnabled: Bool {
    showUsageLimits || showKeepAwake || showResources || showListeningPorts || showCLITools
  }

  /// Resets only the bottom status bar visibility, pills, and style, preserving opt-in Memory Usage Badges.
  func resetStatusBarDefaults() {
    showStatusBar = true
    showUsageLimits = true
    showKeepAwake = true
    showResources = true
    showListeningPorts = true
    showCLITools = true
    barStyle = .hairlineFlat
  }

  func resetDefaults() {
    resetStatusBarDefaults()
    showSidebarMemory = false
    showTabMemory = false
  }

  private func persist(_ value: Bool, forKey key: String) {
    defaults.set(value, forKey: key)
  }

  private static func readBool(_ defaults: UserDefaults, key: String, defaultValue: Bool) -> Bool {
    guard defaults.object(forKey: key) != nil else { return defaultValue }
    return defaults.bool(forKey: key)
  }
}
