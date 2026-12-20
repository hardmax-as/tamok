import AppKit
import CoreGraphics
import Observation
import SwiftUI

/// Atmosphere backdrop behind the Mac Workspace's Liquid Glass chrome (`TAM-266`).
nonisolated enum WorkspaceBackdrop: String, CaseIterable, Identifiable, Codable, Sendable {
  case tamokdalen
  case dark
  case light

  var id: String {
    rawValue
  }

  var title: String {
    switch self {
    case .tamokdalen: "Tamokdalen"
    case .dark: "Dark"
    case .light: "Light"
    }
  }

  var subtitle: String {
    switch self {
    case .tamokdalen: "Fjord-night valley sky with subtle aurora glow"
    case .dark: "Polarnatt neutral dark"
    case .light: "Daggry crisp light"
    }
  }

  var isDefault: Bool {
    self == .tamokdalen
  }

  var colorScheme: ColorScheme {
    self == .light ? .light : .dark
  }
}

/// Dark-mode backdrop used when `System` appearance is active (`TAM-266`).
nonisolated enum WorkspaceSystemDarkBackdrop: String, CaseIterable, Identifiable, Codable, Sendable {
  case tamokdalen
  case dark

  var id: String {
    rawValue
  }

  var title: String {
    switch self {
    case .tamokdalen: "Tamokdalen"
    case .dark: "Dark"
    }
  }

  var backdrop: WorkspaceBackdrop {
    switch self {
    case .tamokdalen: .tamokdalen
    case .dark: .dark
    }
  }

  var isDefault: Bool {
    self == .tamokdalen
  }
}

/// User-facing backdrop choice in Settings and Onboarding: explicit atmosphere or macOS System auto-switching.
nonisolated enum WorkspaceBackdropSelection: String, CaseIterable, Identifiable, Sendable {
  case tamokdalen
  case dark
  case light
  case system

  var id: String {
    rawValue
  }

  var title: String {
    switch self {
    case .tamokdalen: WorkspaceBackdrop.tamokdalen.title
    case .dark: WorkspaceBackdrop.dark.title
    case .light: WorkspaceBackdrop.light.title
    case .system: "System"
    }
  }

  var subtitle: String {
    switch self {
    case .tamokdalen: WorkspaceBackdrop.tamokdalen.subtitle
    case .dark: WorkspaceBackdrop.dark.subtitle
    case .light: WorkspaceBackdrop.light.subtitle
    case .system: "Matches macOS dark & light"
    }
  }

  var isDefault: Bool {
    self == .tamokdalen
  }
}

/// Liquid Glass surface treatment for the Mac Workspace chrome (`TAM-266`).
nonisolated enum WorkspaceGlassStyle: String, CaseIterable, Identifiable, Codable, Sendable {
  case subtleStep
  case monolithGlass
  case auroraVeil
  case auroraCrown
  case reededAuroraGlass

  var id: String {
    rawValue
  }

  var title: String {
    switch self {
    case .subtleStep: "Subtle Step"
    case .monolithGlass: "Monolith Glass"
    case .auroraVeil: "Aurora Veil"
    case .auroraCrown: "Aurora Crown"
    case .reededAuroraGlass: "Reeded Aurora Glass"
    }
  }

  var subtitle: String {
    switch self {
    case .subtleStep: "Unified glass with a gentle sidebar tonal step"
    case .monolithGlass: "Uniform glass tone across sidebar, center, and inspector"
    case .auroraVeil: "Soft frosted aurora veil over sidebar chrome"
    case .auroraCrown: "Northern-lights glow concentrated along the top crown"
    case .reededAuroraGlass: "Subtle vertical reeded glass with gentle aurora edge tint"
    }
  }

  var isDefault: Bool {
    self == .subtleStep
  }
}

/// Minimum dynamic text contrast applied by SwiftTerm against the active backdrop tone.
nonisolated enum TerminalContrastLevel: String, CaseIterable, Identifiable, Codable, Sendable {
  case off
  case standard
  case high

  var id: String {
    rawValue
  }

  var title: String {
    switch self {
    case .off: "Off"
    case .standard: "Auto (AA)"
    case .high: "High"
    }
  }

  var ratio: CGFloat {
    switch self {
    case .off: 1.0
    case .standard: 4.5
    case .high: 6.0
    }
  }

  var isDefault: Bool {
    self == .standard
  }
}

nonisolated enum WorkspaceGlassRegion: String, Hashable, Sendable {
  case main
  case sidebar
  case inspector
}

/// Persisted backdrop, glass style, and first-run onboarding state (`TAM-266`).
@Observable
final class WorkspaceAppearanceStore {
  static let backdropKey = "workspace.appearance.backdrop"
  static let followsSystemKey = "workspace.appearance.followsSystemAppearance"
  static let systemDarkBackdropKey = "workspace.appearance.systemDarkBackdrop"
  static let glassStyleKey = "workspace.appearance.glassStyle"
  static let terminalContrastKey = "workspace.appearance.terminalContrast"
  static let terminalFontSizeKey = "workspace.appearance.terminalFontSize"
  static let folderIconStyleKey = "workspace.appearance.folderIconStyle"
  static let onboardingCompletedKey = "workspace.appearance.onboardingCompleted"

  nonisolated static let defaultTerminalFontSize: CGFloat = 13
  nonisolated static let minTerminalFontSize: CGFloat = 9
  nonisolated static let maxTerminalFontSize: CGFloat = 28
  nonisolated static let terminalFontSizeStep: CGFloat = 1

  nonisolated static func clampedTerminalFontSize(_ size: CGFloat) -> CGFloat {
    guard size.isFinite else { return defaultTerminalFontSize }
    let rounded = size.rounded()
    return min(max(rounded, minTerminalFontSize), maxTerminalFontSize)
  }

  private let defaults: UserDefaults?

  var backdrop: WorkspaceBackdrop {
    didSet { defaults?.set(backdrop.rawValue, forKey: Self.backdropKey) }
  }

  var followsSystemAppearance: Bool {
    didSet { defaults?.set(followsSystemAppearance, forKey: Self.followsSystemKey) }
  }

  var systemDarkBackdrop: WorkspaceSystemDarkBackdrop {
    didSet { defaults?.set(systemDarkBackdrop.rawValue, forKey: Self.systemDarkBackdropKey) }
  }

  var glassStyle: WorkspaceGlassStyle {
    didSet { defaults?.set(glassStyle.rawValue, forKey: Self.glassStyleKey) }
  }

  var terminalContrast: TerminalContrastLevel {
    didSet { defaults?.set(terminalContrast.rawValue, forKey: Self.terminalContrastKey) }
  }

  var terminalFontSize: CGFloat {
    didSet {
      let clamped = Self.clampedTerminalFontSize(terminalFontSize)
      if clamped != terminalFontSize {
        terminalFontSize = clamped
        return
      }
      defaults?.set(Double(terminalFontSize), forKey: Self.terminalFontSizeKey)
    }
  }

  var folderIconStyle: SidebarFolderIconStyle {
    didSet { defaults?.set(folderIconStyle.rawValue, forKey: Self.folderIconStyleKey) }
  }

  private(set) var hasCompletedOnboarding: Bool

  init(defaults: UserDefaults? = nil, returningUser: Bool = false) {
    self.defaults = defaults
    let storedBackdrop = defaults?.string(forKey: Self.backdropKey).flatMap(WorkspaceBackdrop.init(rawValue:))
    let storedFollowsSystem = defaults?.object(forKey: Self.followsSystemKey) as? Bool
    let storedSystemDark = defaults?.string(forKey: Self.systemDarkBackdropKey)
      .flatMap(WorkspaceSystemDarkBackdrop.init(rawValue:))
    let storedStyle = defaults?.string(forKey: Self.glassStyleKey).flatMap(WorkspaceGlassStyle.init(rawValue:))
    let storedContrast = defaults?.string(forKey: Self.terminalContrastKey)
      .flatMap(TerminalContrastLevel.init(rawValue:))
    let storedFontSize = (defaults?.object(forKey: Self.terminalFontSizeKey) as? NSNumber)
      .map { Self.clampedTerminalFontSize(CGFloat($0.doubleValue)) }
    let storedFolderStyle = defaults?.string(forKey: Self.folderIconStyleKey)
      .flatMap(SidebarFolderIconStyle.init(rawValue:))
    backdrop = storedBackdrop ?? .tamokdalen
    followsSystemAppearance = storedFollowsSystem ?? false
    systemDarkBackdrop = storedSystemDark ?? .tamokdalen
    glassStyle = storedStyle ?? .subtleStep
    terminalContrast = storedContrast ?? .standard
    terminalFontSize = storedFontSize ?? Self.defaultTerminalFontSize
    folderIconStyle = storedFolderStyle ?? .aurora
    if let defaults {
      let recorded = defaults.bool(forKey: Self.onboardingCompletedKey)
      let customized = storedBackdrop != nil || storedFollowsSystem != nil || storedSystemDark != nil ||
        storedStyle != nil || storedContrast != nil || storedFontSize != nil || storedFolderStyle != nil
      hasCompletedOnboarding = recorded || customized || returningUser
    } else {
      hasCompletedOnboarding = true
    }
  }

  var backdropSelection: WorkspaceBackdropSelection {
    get {
      if followsSystemAppearance {
        return .system
      }
      switch backdrop {
      case .tamokdalen: return .tamokdalen
      case .dark: return .dark
      case .light: return .light
      }
    }
    set {
      switch newValue {
      case .tamokdalen:
        followsSystemAppearance = false
        backdrop = .tamokdalen
      case .dark:
        followsSystemAppearance = false
        backdrop = .dark
      case .light:
        followsSystemAppearance = false
        backdrop = .light
      case .system:
        followsSystemAppearance = true
      }
    }
  }

  /// Nil when following macOS appearance so SwiftUI lets the system switch light/dark live.
  var preferredColorScheme: ColorScheme? {
    followsSystemAppearance ? nil : backdrop.colorScheme
  }

  func resolvedBackdrop(for systemColorScheme: ColorScheme) -> WorkspaceBackdrop {
    guard followsSystemAppearance else { return backdrop }
    return systemColorScheme == .light ? .light : systemDarkBackdrop.backdrop
  }

  var shouldPresentOnboarding: Bool {
    defaults != nil && !hasCompletedOnboarding
  }

  var selectionSummary: String {
    "\(backdropSelection.title) · \(glassStyle.title)"
  }

  func completeOnboarding() {
    hasCompletedOnboarding = true
    defaults?.set(true, forKey: Self.onboardingCompletedKey)
  }

  var canIncreaseTerminalFontSize: Bool {
    terminalFontSize < Self.maxTerminalFontSize
  }

  var canDecreaseTerminalFontSize: Bool {
    terminalFontSize > Self.minTerminalFontSize
  }

  var isDefaultTerminalFontSize: Bool {
    terminalFontSize == Self.defaultTerminalFontSize
  }

  func increaseTerminalFontSize() {
    terminalFontSize = Self.clampedTerminalFontSize(terminalFontSize + Self.terminalFontSizeStep)
  }

  func decreaseTerminalFontSize() {
    terminalFontSize = Self.clampedTerminalFontSize(terminalFontSize - Self.terminalFontSizeStep)
  }

  func stepTerminalFontSize(by delta: Int) {
    guard delta != 0 else { return }
    terminalFontSize = Self.clampedTerminalFontSize(terminalFontSize + CGFloat(delta) * Self.terminalFontSizeStep)
  }

  func resetTerminalFontSize() {
    terminalFontSize = Self.defaultTerminalFontSize
  }

  var isDefault: Bool {
    !followsSystemAppearance && backdrop.isDefault && systemDarkBackdrop.isDefault &&
      glassStyle.isDefault && terminalContrast.isDefault && isDefaultTerminalFontSize &&
      folderIconStyle.isDefault
  }

  func resetDefaults() {
    followsSystemAppearance = false
    backdrop = .tamokdalen
    systemDarkBackdrop = .tamokdalen
    glassStyle = .subtleStep
    terminalContrast = .standard
    terminalFontSize = Self.defaultTerminalFontSize
    folderIconStyle = .aurora
  }
}
