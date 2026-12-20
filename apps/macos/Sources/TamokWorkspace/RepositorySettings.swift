import Foundation
import Observation

/// Per-repository or global Git forge lookup preference (TAM-278).
enum GitForgePreference: String, Codable, Equatable, CaseIterable, Sendable, Identifiable {
  case automatic
  case github
  case off

  var id: String {
    rawValue
  }

  var label: String {
    switch self {
    case .automatic: "Automatic"
    case .github: "GitHub"
    case .off: "Off"
    }
  }
}

/// Merge strategy used only when the user explicitly clicks a merge action. Tamok never auto-merges.
enum PullRequestMergeStrategy: String, Codable, Equatable, CaseIterable, Sendable, Identifiable {
  case merge
  case squash
  case rebase

  var id: String {
    rawValue
  }

  var label: String {
    switch self {
    case .merge: "Merge"
    case .squash: "Squash"
    case .rebase: "Rebase"
    }
  }
}

/// Non-destructive action after a pull request merges. Tamok never silently deletes or archives worktrees.
enum PostMergeWorktreeAction: String, Codable, Equatable, CaseIterable, Sendable, Identifiable {
  case doNothing
  case markForCleanup

  var id: String {
    rawValue
  }

  var label: String {
    switch self {
    case .doNothing: "Do nothing"
    case .markForCleanup: "Highlight for cleanup"
    }
  }
}

/// Global defaults inherited by repositories that do not set an explicit override.
struct GlobalRepositorySettings: Codable, Equatable, Sendable {
  var copyIgnoredFiles = false
  var copyUntrackedFiles = false
  var defaultWorktreeParentDirectory: String?
  var gitForge: GitForgePreference = .automatic
  var mergeStrategy: PullRequestMergeStrategy = .merge
  var postMergeAction: PostMergeWorktreeAction = .doNothing
}

/// Per-repository overrides; nil fields inherit from `GlobalRepositorySettings`.
struct RepositorySettingsOverride: Codable, Equatable, Sendable {
  var baseBranch: String?
  var copyIgnoredFiles: Bool?
  var copyUntrackedFiles: Bool?
  var defaultDirectory: String?
  var gitForge: GitForgePreference?
  var mergeStrategy: PullRequestMergeStrategy?
  var postMergeAction: PostMergeWorktreeAction?

  var isEmpty: Bool {
    baseBranch == nil
      && copyIgnoredFiles == nil
      && copyUntrackedFiles == nil
      && defaultDirectory == nil
      && gitForge == nil
      && mergeStrategy == nil
      && postMergeAction == nil
  }
}

/// Effective settings for a repository after combining global defaults and per-repository overrides.
struct ResolvedRepositorySettings: Equatable, Sendable {
  let baseBranch: String?
  let copyIgnoredFiles: Bool
  let copyUntrackedFiles: Bool
  let defaultDirectory: String?
  let gitForge: GitForgePreference
  let mergeStrategy: PullRequestMergeStrategy
  let postMergeAction: PostMergeWorktreeAction

  static let `default` = ResolvedRepositorySettings(
    baseBranch: nil,
    copyIgnoredFiles: false,
    copyUntrackedFiles: false,
    defaultDirectory: nil,
    gitForge: .automatic,
    mergeStrategy: .merge,
    postMergeAction: .doNothing
  )
}

/// Pure validation helpers for repository settings fields.
nonisolated enum RepositorySettingsValidation {
  /// Validates an absolute directory path for new worktrees. Returns nil when blank or invalid.
  static func sanitizeDirectoryPath(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !trimmed.contains("\0") else { return nil }
    let expanded = (trimmed as NSString).expandingTildeInPath
    guard expanded.hasPrefix("/") else { return nil }
    let normalized = URL(filePath: expanded).standardizedFileURL.path
    return normalized.isEmpty ? nil : normalized
  }

  /// Validates a stored base branch or remote ref name.
  static func sanitizeBaseBranch(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
          trimmed.utf8.count <= 200,
          !trimmed.contains(where: { $0.isWhitespace || $0.isNewline || $0 == "\0" })
    else {
      return nil
    }
    return trimmed
  }
}

/// Persists global repository defaults and per-repository overrides keyed by canonical resolved path.
@Observable
final class WorkspaceRepositorySettingsStore {
  static let globalKey = "workspace.repositorySettings.global"
  static let overridesKey = "workspace.repositorySettings.overrides"

  private let defaults: UserDefaults
  private(set) var global: GlobalRepositorySettings
  private(set) var overrides: [String: RepositorySettingsOverride]

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    if let data = defaults.data(forKey: Self.globalKey),
       var decoded = try? JSONDecoder().decode(GlobalRepositorySettings.self, from: data)
    {
      decoded.defaultWorktreeParentDirectory = RepositorySettingsValidation.sanitizeDirectoryPath(
        decoded.defaultWorktreeParentDirectory
      )
      global = decoded
    } else {
      global = GlobalRepositorySettings()
    }

    if let data = defaults.data(forKey: Self.overridesKey),
       let decoded = try? JSONDecoder().decode([String: RepositorySettingsOverride].self, from: data)
    {
      var normalized: [String: RepositorySettingsOverride] = [:]
      for (key, value) in decoded {
        let sanitized = Self.sanitize(value)
        if !sanitized.isEmpty {
          normalized[LocalRepositories.resolvedPath(key)] = sanitized
        }
      }
      overrides = normalized
    } else {
      overrides = [:]
    }
  }

  func canonicalKey(for repoPath: String) -> String {
    LocalRepositories.resolvedPath(repoPath)
  }

  func updateGlobal(_ update: (inout GlobalRepositorySettings) -> Void) {
    var copy = global
    update(&copy)
    copy.defaultWorktreeParentDirectory = RepositorySettingsValidation.sanitizeDirectoryPath(
      copy.defaultWorktreeParentDirectory
    )
    global = copy
    saveGlobal()
  }

  func resetGlobal() {
    global = GlobalRepositorySettings()
    defaults.removeObject(forKey: Self.globalKey)
  }

  func override(for repoPath: String) -> RepositorySettingsOverride {
    let key = canonicalKey(for: repoPath)
    return overrides[key] ?? overrides[repoPath] ?? RepositorySettingsOverride()
  }

  func setOverride(_ override: RepositorySettingsOverride, for repoPath: String) {
    let key = canonicalKey(for: repoPath)
    let sanitized = Self.sanitize(override)
    if sanitized.isEmpty {
      overrides.removeValue(forKey: key)
    } else {
      overrides[key] = sanitized
    }
    if key != repoPath {
      overrides.removeValue(forKey: repoPath)
    }
    saveOverrides()
  }

  func updateOverride(for repoPath: String, _ update: (inout RepositorySettingsOverride) -> Void) {
    var current = override(for: repoPath)
    update(&current)
    setOverride(current, for: repoPath)
  }

  func resetOverride(for repoPath: String) {
    let key = canonicalKey(for: repoPath)
    let removedCanonical = overrides.removeValue(forKey: key) != nil
    let removedRaw = key != repoPath && overrides.removeValue(forKey: repoPath) != nil
    if removedCanonical || removedRaw {
      saveOverrides()
    }
  }

  func resolved(for repoPath: String) -> ResolvedRepositorySettings {
    let repoOverride = override(for: repoPath)
    return ResolvedRepositorySettings(
      baseBranch: repoOverride.baseBranch,
      copyIgnoredFiles: repoOverride.copyIgnoredFiles ?? global.copyIgnoredFiles,
      copyUntrackedFiles: repoOverride.copyUntrackedFiles ?? global.copyUntrackedFiles,
      defaultDirectory: repoOverride.defaultDirectory ?? global.defaultWorktreeParentDirectory,
      gitForge: repoOverride.gitForge ?? global.gitForge,
      mergeStrategy: repoOverride.mergeStrategy ?? global.mergeStrategy,
      postMergeAction: repoOverride.postMergeAction ?? global.postMergeAction
    )
  }

  func allowsGitHubLookups(for repoPath: String) -> Bool {
    resolved(for: repoPath).gitForge != .off
  }

  private static func sanitize(_ value: RepositorySettingsOverride) -> RepositorySettingsOverride {
    var sanitized = value
    sanitized.baseBranch = RepositorySettingsValidation.sanitizeBaseBranch(value.baseBranch)
    sanitized.defaultDirectory = RepositorySettingsValidation.sanitizeDirectoryPath(value.defaultDirectory)
    return sanitized
  }

  private func saveGlobal() {
    defaults.set(try? JSONEncoder().encode(global), forKey: Self.globalKey)
  }

  private func saveOverrides() {
    if overrides.isEmpty {
      defaults.removeObject(forKey: Self.overridesKey)
    } else {
      defaults.set(try? JSONEncoder().encode(overrides), forKey: Self.overridesKey)
    }
  }
}
