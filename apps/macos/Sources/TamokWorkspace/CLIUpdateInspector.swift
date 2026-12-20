import Foundation
import Observation

/// Local CLI tools inspected on explicit user request from the status bar popover.
nonisolated enum CLIToolID: String, CaseIterable, Identifiable, Sendable {
  case claude
  case codex
  case agy
  case opencode
  case pi
  case zmx
  case rosta

  var id: String {
    rawValue
  }

  var displayName: String {
    switch self {
    case .claude: "Claude Code"
    case .codex: "Codex"
    case .agy: "Gemini (Antigravity)"
    case .opencode: "OpenCode"
    case .pi: "Pi"
    case .zmx: "zmx"
    case .rosta: "rosta / Host"
    }
  }

  /// Executable filenames searched in restricted local/Homebrew/system directories.
  var binaryNames: [String] {
    switch self {
    case .claude: ["claude"]
    case .codex: ["codex"]
    case .agy: ["agy"]
    case .opencode: ["opencode"]
    case .pi: ["pi"]
    case .zmx: ["zmx"]
    case .rosta: ["rosta", "tamok-host"]
    }
  }

  var versionArguments: [String] {
    switch self {
    case .zmx: ["version"]
    case .claude, .codex, .agy, .opencode, .pi, .rosta: ["--version"]
    }
  }
}

nonisolated struct CLIToolStatus: Identifiable, Equatable, Sendable {
  let tool: CLIToolID
  let executablePath: String?
  let version: String?
  let updateCommand: String

  var id: CLIToolID {
    tool
  }

  var isInstalled: Bool {
    executablePath != nil
  }

  var displayVersion: String {
    if isBundledRosta {
      if let bundleVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
         !bundleVersion.isEmpty, version == nil || version == "0.0.1"
      {
        return bundleVersion
      }
      return version ?? "Bundled"
    }
    if let version, !version.isEmpty {
      return version
    }
    return isInstalled ? "Installed" : "Not installed"
  }

  /// True when Rosta / `tamok-host` is bundled inside Tamok Workspace and updated through Sparkle.
  var isBundledRosta: Bool {
    tool == .rosta && updateCommand == "tamok-host --version"
  }

  /// Whether this tool should be included in bulk "Update All" / "Install Missing" actions.
  /// Bundled Rosta updates through Sparkle (not a shell command), and legacy `zmx` is skipped from "Install Missing".
  var isActionableBatchTarget: Bool {
    if isBundledRosta {
      return false
    }
    if tool == .zmx, !isInstalled {
      return false
    }
    return true
  }
}

nonisolated enum CLIBatchAction: String, Equatable, Sendable {
  case updateInstalled
  case installMissing
}

nonisolated struct CLIBatchPlan: Equatable, Sendable {
  let action: CLIBatchAction
  let tools: [CLIToolStatus]
  let command: String

  var count: Int {
    tools.count
  }
}

/// On-demand local CLI version inspector.
///
/// Never runs on app launch or on a background timer. Executes only bounded `--version` / `version`
/// probes against a restricted set of known local, Homebrew, and system directories.
nonisolated struct CLIUpdateInspector: Sendable {
  typealias VersionRunner = @Sendable (
    _ executable: String,
    _ arguments: [String],
    _ environment: [String: String],
    _ timeout: Duration
  ) -> Data?

  static let defaultTimeout: Duration = .seconds(3)
  static let maxVersionOutputBytes = 16 * 1024
  static let maxVersionCharacters = 48

  let searchDirectories: [String]
  let bundledHostHelper: String?
  private let runVersion: VersionRunner
  private let isExecutable: @Sendable (String) -> Bool

  init(
    homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
    bundledHostHelper: String? = BundledHostInstallation.current?.helper.path,
    searchDirectories: [String]? = nil,
    runVersion: @escaping VersionRunner = CLIUpdateInspector.defaultRunVersion,
    isExecutable: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
  ) {
    self.searchDirectories = searchDirectories ?? Self.restrictedDirectories(home: homeDirectory)
    self.bundledHostHelper = bundledHostHelper
    self.runVersion = runVersion
    self.isExecutable = isExecutable
  }

  /// Restricted PATH entries: known user tool locations, Homebrew, and system binaries only.
  static func restrictedDirectories(home: URL) -> [String] {
    let userSubpaths = [
      ".local/bin",
      ".opencode/bin",
      ".bun/bin",
      ".cargo/bin",
      ".npm-global/bin",
      ".volta/bin",
      ".nix-profile/bin",
    ]
    return userSubpaths.map { home.appending(path: $0).path } + [
      "/opt/homebrew/bin",
      "/usr/local/bin",
      "/opt/local/bin",
      "/usr/bin",
      "/bin",
    ]
  }

  @concurrent func inspectAll() async -> [CLIToolStatus] {
    let env = restrictedEnvironment()
    return CLIToolID.allCases.map { inspect($0, environment: env) }
  }

  func inspect(_ tool: CLIToolID, environment: [String: String]? = nil) -> CLIToolStatus {
    let path = resolveExecutable(for: tool)
    let version: String?
    if let path {
      let data = runVersion(path, tool.versionArguments, environment ?? restrictedEnvironment(), Self.defaultTimeout)
      version = data.flatMap { String(bytes: $0, encoding: .utf8) }.flatMap(Self.parseVersion(from:))
    } else {
      version = nil
    }
    return CLIToolStatus(
      tool: tool,
      executablePath: path,
      version: version,
      updateCommand: Self.updateCommand(for: tool, installedPath: path)
    )
  }

  func resolveExecutable(for tool: CLIToolID) -> String? {
    var candidates: [String] = []
    if tool == .rosta, let bundledHostHelper, !bundledHostHelper.isEmpty {
      candidates.append(bundledHostHelper)
    }
    for name in tool.binaryNames {
      for directory in searchDirectories where directory.hasPrefix("/") {
        candidates.append(URL(fileURLWithPath: directory).appending(path: name).path)
      }
    }
    var seen = Set<String>()
    for candidate in candidates where seen.insert(candidate).inserted {
      if isExecutable(candidate) {
        return candidate
      }
    }
    return nil
  }

  /// Extracts a clean, single-line version string from raw `--version` output.
  static func parseVersion(from output: String) -> String? {
    let stripped = output.unicodeScalars.filter { scalar in
      scalar == "\n" || scalar == "\r" || scalar == "\t" || !CharacterSet.controlCharacters.contains(scalar)
    }
    let lines = String(String.UnicodeScalarView(stripped))
      .split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    guard let firstLine = lines.first else { return nil }
    if let semver = extractSemver(from: firstLine) {
      return semver
    }
    return String(firstLine.prefix(maxVersionCharacters))
  }

  /// Maps each CLI tool and install location to an explicit, user-runnable update or install command.
  static func updateCommand(for tool: CLIToolID, installedPath: String?) -> String {
    let resolvedPath = installedPath.map(Self.resolvedInstallPath)
    let isHomebrew = installedPath.map(Self.isHomebrewPath) == true || resolvedPath.map(Self.isHomebrewPath) == true
    switch tool {
    case .claude:
      return claudeUpdateCommand(installedPath: installedPath, resolvedPath: resolvedPath, isHomebrew: isHomebrew)
    case .codex:
      guard installedPath != nil else {
        return "npm install -g @openai/codex"
      }
      return isHomebrew ? "brew upgrade --cask codex" : "npm update -g @openai/codex"
    case .agy:
      guard installedPath != nil else {
        return "brew install --cask antigravity"
      }
      return isHomebrew ? "brew upgrade --cask antigravity" : "agy update"
    case .opencode:
      guard installedPath != nil else {
        return "brew install opencode"
      }
      return isHomebrew ? "brew upgrade opencode" : "opencode upgrade"
    case .pi:
      return piUpdateCommand(installedPath: installedPath, resolvedPath: resolvedPath, isHomebrew: isHomebrew)
    case .zmx:
      return installedPath != nil ? "brew upgrade zmx" : "brew install zmx"
    case .rosta:
      return isHomebrew ? "brew upgrade tamok" : "tamok-host --version"
    }
  }

  /// Builds a sequential shell command that updates all installed tools or installs all missing agent CLIs.
  static func batchPlan(for statuses: [CLIToolStatus], action: CLIBatchAction) -> CLIBatchPlan? {
    let selected = statuses.filter { status in
      guard status.isActionableBatchTarget else { return false }
      return action == .updateInstalled ? status.isInstalled : !status.isInstalled
    }
    guard !selected.isEmpty else { return nil }
    let steps = selected.map { status in
      let label = shellSingleQuoted(status.tool.displayName)
      return "printf '\\n==> %s\\n' \(label); \(status.updateCommand)"
    }
    return CLIBatchPlan(action: action, tools: selected, command: steps.joined(separator: "; "))
  }

  private static func shellSingleQuoted(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }

  private static func claudeUpdateCommand(
    installedPath: String?,
    resolvedPath: String?,
    isHomebrew: Bool
  ) -> String {
    guard let installedPath else {
      return "npm install -g @anthropic-ai/claude-code"
    }
    if isHomebrew {
      return "brew upgrade --cask claude-code"
    }
    if isNpmManagedPath(installedPath) || resolvedPath.map(Self.isNpmManagedPath) == true {
      return "npm update -g @anthropic-ai/claude-code"
    }
    return "claude update"
  }

  private static func piUpdateCommand(
    installedPath: String?,
    resolvedPath: String?,
    isHomebrew: Bool
  ) -> String {
    guard let installedPath else {
      return "npm install -g @earendil-works/pi-coding-agent"
    }
    if isHomebrew {
      return "brew upgrade pi"
    }
    if isNpmManagedPath(installedPath) || resolvedPath.map(Self.isNpmManagedPath) == true {
      return "npm update -g @earendil-works/pi-coding-agent"
    }
    return "pi update pi"
  }

  private static func resolvedInstallPath(_ path: String) -> String {
    guard FileManager.default.fileExists(atPath: path) else { return path }
    return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
  }

  private static func isHomebrewPath(_ path: String) -> Bool {
    path.hasPrefix("/opt/homebrew/")
      || path.hasPrefix("/usr/local/Cellar/")
      || path.hasPrefix("/usr/local/Caskroom/")
      || path.contains("/homebrew/")
  }

  private static func isNpmManagedPath(_ path: String) -> Bool {
    path.contains("node_modules")
      || path.contains("/.npm-global/")
      || path.contains("/.nvm/")
      || path.contains("/.volta/")
      || path.contains("/.fnm/")
      || path.contains("/.nodenv/")
      || path.contains("/.bun/")
  }

  private static func extractSemver(from line: String) -> String? {
    let pattern = #"(?:v)?(\d+\.\d+\.\d+(?:[-+][0-9A-Za-z.-]+)?)"#
    guard let regex = try? NSRegularExpression(pattern: pattern),
          let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
          let range = Range(match.range(at: 1), in: line)
    else { return nil }
    return String(line[range].prefix(maxVersionCharacters))
  }

  private func restrictedEnvironment() -> [String: String] {
    [
      "PATH": searchDirectories.joined(separator: ":"),
      "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
      "LANG": "en_US.UTF-8",
    ]
  }

  private static func defaultRunVersion(
    _ executable: String,
    _ arguments: [String],
    _ environment: [String: String],
    _ timeout: Duration
  ) -> Data? {
    LocalCommand.read(
      executable,
      arguments,
      environment: environment,
      timeout: timeout,
      maxBytes: maxVersionOutputBytes
    )
  }
}

/// Observable on-demand store for local CLI tool inspection. Never runs automatically on launch.
@Observable
final class CLIUpdateStore {
  private let inspector: CLIUpdateInspector
  private(set) var statuses: [CLIToolStatus] = []
  private(set) var isChecking = false
  private(set) var lastCheckedAt: Date?

  init(inspector: CLIUpdateInspector = CLIUpdateInspector()) {
    self.inspector = inspector
  }

  var installedCount: Int {
    statuses.filter(\.isInstalled).count
  }

  func inspect() async {
    guard !isChecking else { return }
    isChecking = true
    defer { isChecking = false }
    let results = await inspector.inspectAll()
    guard !Task.isCancelled else { return }
    statuses = results
    lastCheckedAt = Date()
  }
}
