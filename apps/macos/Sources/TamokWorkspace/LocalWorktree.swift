import Darwin
import Foundation
import TamokProtocol

/// One sheet owns one draft. Its pinned commit and submission state never enter restoration.
@Observable
final class LocalWorktreeDraft: Identifiable {
  let repo: RepoEntry
  let resolvedSettings: ResolvedRepositorySettings
  var branch = "" {
    didSet {
      if revision != nil {
        message = nil
      }
    }
  }

  var selectedBaseRef: String?
  var fetchRemoteBranch = false
  var copyIgnoredFiles: Bool
  var copyUntrackedFiles: Bool
  var openFirstTerminal = true
  var customDestinationDirectory: String {
    didSet {
      if revision != nil {
        message = nil
      }
    }
  }

  private(set) var defaultBaseRefName = "HEAD"
  private(set) var availableRefs: [LocalWorktreeRef] = []
  private(set) var revision: String?
  private(set) var message: String?
  private(set) var warningMessage: String?
  private(set) var lastCopyReport: WorktreeFileCopyReport?
  private(set) var submitting = false
  private(set) var created = false

  init(repo: RepoEntry, resolvedSettings: ResolvedRepositorySettings = .default) {
    self.repo = repo
    self.resolvedSettings = resolvedSettings
    selectedBaseRef = resolvedSettings.baseBranch
    copyIgnoredFiles = resolvedSettings.copyIgnoredFiles
    copyUntrackedFiles = resolvedSettings.copyUntrackedFiles
    customDestinationDirectory = resolvedSettings.defaultDirectory ?? ""
  }

  var selectedRefObject: LocalWorktreeRef? {
    guard let selectedBaseRef else { return nil }
    return availableRefs.first { $0.name == selectedBaseRef }
  }

  var canFetchRemoteBranch: Bool {
    selectedRefObject?.isRemote == true
  }

  var hasInvalidCustomDestination: Bool {
    let trimmed = customDestinationDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    return RepositorySettingsValidation.sanitizeDirectoryPath(trimmed) == nil
  }

  var destinationParent: URL? {
    let trimmed = customDestinationDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty {
      guard let sanitized = RepositorySettingsValidation.sanitizeDirectoryPath(trimmed) else { return nil }
      return URL(filePath: LocalWorktree.canonicalizedParentPath(sanitized))
    }
    let sibling = repo.worktrees?.first { !$0.isMain && !$0.path.hasPrefix(repo.id + "/") }
    return sibling.map { URL(filePath: $0.path).deletingLastPathComponent() }
      ?? URL(filePath: repo.id + "-worktrees")
  }

  var destination: URL? {
    guard LocalWorktree.validName(branch), let parent = destinationParent else { return nil }
    return parent.appending(component: branch.replacingOccurrences(of: "/", with: "-"))
  }

  func load() async {
    let refs = await LocalWorktree.listRefs(repo)
    let defaultBranch = await LocalWorktree.defaultBranchName(repo)
    availableRefs = refs
    defaultBaseRefName = defaultBranch ?? "HEAD"
    if let selected = selectedBaseRef, !refs.contains(where: { $0.name == selected }) {
      selectedBaseRef = nil
    }
    fetchRemoteBranch = selectedRefObject?.isRemote == true
    await resolveSelectedRevision()
  }

  func selectBaseRef(_ refName: String?) async {
    selectedBaseRef = refName
    fetchRemoteBranch = selectedRefObject?.isRemote == true
    await resolveSelectedRevision()
  }

  private func resolveSelectedRevision() async {
    let resolved = await LocalWorktree.resolveRevision(repo, ref: selectedBaseRef)
    revision = resolved
    if resolved == nil {
      message = "Could not read the selected base commit. Check that the repository has commits and refresh."
    } else {
      message = nil
    }
  }

  func confirm(in workspace: Workspace) async -> Bool {
    guard !submitting, !created, let initialRevision = revision, let destination else { return false }
    message = nil
    warningMessage = nil
    submitting = true
    defer { submitting = false }
    do {
      var targetRevision = initialRevision
      if fetchRemoteBranch,
         let remoteRef = selectedRefObject,
         let remote = remoteRef.remoteName,
         let remoteBranch = remoteRef.remoteBranch
      {
        try await LocalWorktree.fetchRemote(repo, remote: remote, branch: remoteBranch)
        guard let refreshed = await LocalWorktree.resolveRevision(repo, ref: remoteRef.name) else {
          throw LocalWorktree.Failure("Fetched \(remoteRef.name), but could not resolve its commit.")
        }
        targetRevision = refreshed
        revision = refreshed
      }
      try await LocalWorktree.create(repo: repo, revision: targetRevision, branch: branch, destination: destination)
      if copyIgnoredFiles || copyUntrackedFiles {
        let options = WorktreeFileCopyOptions(copyIgnored: copyIgnoredFiles, copyUntracked: copyUntrackedFiles)
        let report = await LocalWorktreeFileCopy.copy(from: repo.id, to: destination.path, options: options)
        lastCopyReport = report
        warningMessage = report.warningSummary
      }
      created = true
      workspace.chooseFolder(destination.path)
      if let warningMessage {
        workspace.local?.message = warningMessage
      }
      await workspace.local?.refreshRepositories()
      // Automatically open a first terminal in the new worktree (running trusted tamok.json setup when present).
      if openFirstTerminal, workspace.local?.canStart == true, workspace.layout.panes.allSatisfy({ $0.key == nil }) {
        let ranSetup = workspace.repoScripts.request(
          .setup, in: destination.path, repoRoot: repo.id, workspace: workspace
        )
        if !ranSetup, workspace.repoScripts.pendingApproval == nil {
          workspace.newTerminal(in: destination.path)
        }
      }
      return true
    } catch {
      message = error.localizedDescription
      return false
    }
  }
}

nonisolated enum LocalWorktree {
  struct Failure: LocalizedError {
    let reason: String
    init(_ reason: String) {
      self.reason = reason
    }

    var errorDescription: String? {
      reason
    }
  }

  static func validName(_ branch: String) -> Bool {
    branch.utf8.count <= 120 && branch.wholeMatch(of: /[a-zA-Z0-9][a-zA-Z0-9._\/-]*/) != nil
      && !["HEAD", "main", "master"].contains(branch)
  }

  /// Resolves symlinks on the deepest existing ancestor so `/tmp/trees` becomes `/private/tmp/trees`.
  static func canonicalizedParentPath(_ path: String) -> String {
    let fileManager = FileManager.default
    var current = URL(filePath: path).standardizedFileURL
    var suffix: [String] = []
    while !fileManager.fileExists(atPath: current.path) {
      let next = current.deletingLastPathComponent()
      if next.path == current.path {
        break
      }
      suffix.append(current.lastPathComponent)
      current = next
    }
    var resolved = URL(filePath: LocalRepositories.resolvedPath(current.path))
    for component in suffix.reversed() {
      resolved.append(component: component)
    }
    return resolved.path
  }

  /// Git environment overrides inherited from a launching terminal must not redirect this checkout.
  static let environment = [
    "PATH": "/usr/bin:/bin", "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
    "GIT_ALLOW_PROTOCOL": "", "GIT_NO_LAZY_FETCH": "1", "GIT_TERMINAL_PROMPT": "0",
  ]

  static func arguments(_ repo: RepoEntry) -> [String] {
    [
      "--no-optional-locks", "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false",
      "-c", "submodule.recurse=false", "-C", repo.id,
    ]
  }

  static func read(_ repo: RepoEntry, _ args: [String]) -> Data? {
    LocalCommand.read("/usr/bin/git", arguments(repo) + args, environment: environment)
  }

  @concurrent static func defaultBranchName(_ repo: RepoEntry) async -> String? {
    guard let data = read(repo, ["symbolic-ref", "--short", "HEAD"]),
          let name = String(bytes: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
          !name.isEmpty
    else {
      return nil
    }
    return name
  }

  @concurrent static func listRefs(_ repo: RepoEntry) async -> [LocalWorktreeRef] {
    guard let data = read(
      repo,
      ["for-each-ref", "--format=%(refname)%09%(refname:short)", "refs/heads", "refs/remotes"]
    ), let text = String(bytes: data, encoding: .utf8) else {
      return []
    }
    var refs: [LocalWorktreeRef] = []
    for line in text.split(whereSeparator: \.isNewline) {
      let parts = line.split(separator: "\t", maxSplits: 1)
      guard parts.count == 2,
            let parsed = LocalWorktreeRef.parse(fullRef: String(parts[0]), shortName: String(parts[1]))
      else { continue }
      refs.append(parsed)
    }
    return refs
  }

  @concurrent static func head(_ repo: RepoEntry) async -> String? {
    await resolveRevision(repo, ref: nil)
  }

  @concurrent static func resolveRevision(_ repo: RepoEntry, ref: String?) async -> String? {
    guard catalog(repo) != nil else { return nil }
    let target = (ref ?? "HEAD") + "^{commit}"
    guard let data = read(repo, ["rev-parse", "--verify", target]),
          let hash = String(bytes: data, encoding: .utf8)?.trimmingCharacters(in: .newlines) else { return nil }
    return hash.wholeMatch(of: /[0-9a-f]{40}|[0-9a-f]{64}/) == nil ? nil : hash
  }

  private static let fetchAllowedEnvironmentKeys: Set<String> = [
    "PATH", "HOME", "USER", "LOGNAME", "SSH_AUTH_SOCK", "TMPDIR",
    "LANG", "TERM", "GIT_SSH_VARIANT", "SSH_ASKPASS_REQUIRE",
  ]

  static func fetchEnvironment(
    from host: [String: String] = ProcessInfo.processInfo.environment
  ) -> [String: String] {
    var env = host.filter { key, _ in
      fetchAllowedEnvironmentKeys.contains(key) || key.hasPrefix("LC_")
    }
    env["GIT_TERMINAL_PROMPT"] = "0"
    env["GIT_NO_LAZY_FETCH"] = "1"
    env["GIT_ALLOW_PROTOCOL"] = "https:ssh"
    return env
  }

  static func fetchArguments(for repo: RepoEntry, remote: String, branch: String) -> [String] {
    arguments(repo) + [
      "-c", "protocol.ext.allow=never",
      "-c", "protocol.file.allow=never",
      "-c", "core.sshCommand=ssh",
      "fetch", "--no-tags", "--", remote, branch,
    ]
  }

  @concurrent static func fetchRemote(_ repo: RepoEntry, remote: String, branch: String) async throws {
    guard !remote.isEmpty, !branch.isEmpty,
          !remote.hasPrefix("-"), !branch.hasPrefix("-")
    else {
      throw Failure("Invalid remote branch specification.")
    }
    let result = LocalCommand.read(
      "/usr/bin/git",
      fetchArguments(for: repo, remote: remote, branch: branch),
      environment: fetchEnvironment(),
      timeout: .seconds(20),
      maxBytes: 1024 * 1024
    )
    guard result != nil else {
      throw Failure("Could not fetch \(remote)/\(branch). Check your network or disable Fetch remote branch.")
    }
  }

  private static func catalog(_ repo: RepoEntry) -> Data? {
    guard repo.kind == .git, repo.worktrees?.first?.isMain == true, repo.worktrees?.first?.path == repo.id,
          FileManager.default.fileExists(atPath: repo.id + "/.git"),
          let list = read(repo, ["worktree", "list", "--porcelain", "-z"]),
          list.starts(with: Data(("worktree " + repo.id + "\0").utf8)) else { return nil }
    return list
  }

  private static func filterOverrides(for repo: RepoEntry) throws -> [String] {
    guard let names = read(repo, ["config", "--null", "--name-only", "--list"]),
          let keys = String(bytes: names, encoding: .utf8)
    else {
      throw Failure("Could not read the repository configuration. Check access and try again.")
    }
    var overrides: [String] = []
    for key in keys.split(separator: "\0")
      where key.hasPrefix("filter.")
      && (key.hasSuffix(".process") || key.hasSuffix(".smudge") || key.hasSuffix(".clean"))
    {
      overrides += ["-c", key + "="]
    }
    return overrides
  }

  @concurrent static func create(repo: RepoEntry, revision: String, branch: String, destination: URL) async throws {
    guard let catalog = catalog(repo) else {
      throw Failure("The main checkout has changed. Cancel and refresh the repository.")
    }
    guard !catalog.split(separator: 0).contains(Data(("worktree " + destination.path).utf8)) else {
      throw Failure("A worktree already exists at this registered path. Choose another folder name.")
    }
    guard validName(branch), read(repo, ["check-ref-format", "--branch", branch]) != nil else {
      throw Failure("Enter a valid Git branch name, such as feature/notes.")
    }
    let refs = ["show-ref", "--verify", "--quiet", "refs/heads/" + branch]
    guard read(repo, refs) == nil else { throw Failure("That branch already exists. Choose another name.") }
    let args = try arguments(repo) + filterOverrides(for: repo)
    let reservation = try reserve(destination)
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/git")
    process.arguments = args + ["worktree", "add", "-b", branch, "--", destination.path, revision]
    process.environment = environment
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do {
      try process.run()
    } catch {
      removeEmptyReservation(destination, reservation)
      throw Failure("Could not launch Git. Check the command line tools and try again.")
    }
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      removeEmptyReservation(destination, reservation)
      if read(repo, refs) != nil {
        throw Failure(
          "Checkout failed and the branch exists. Inspect the branch and destination before retrying with another name."
        )
      }
      throw Failure(
        "Git could not add the worktree. Check for branch conflicts, folder permissions or a stale worktree."
      )
    }
  }

  private static func removeEmptyReservation(_ destination: URL, _ reservation: stat) {
    var current = stat()
    if lstat(destination.path, &current) == 0, current.st_ino == reservation.st_ino,
       current.st_dev == reservation.st_dev, current.st_birthtimespec.tv_nsec == reservation.st_birthtimespec.tv_nsec,
       current.st_birthtimespec.tv_sec == reservation.st_birthtimespec.tv_sec
    {
      rmdir(destination.path)
    }
  }

  private static func reserve(_ destination: URL) throws -> stat {
    let parent = destination.deletingLastPathComponent()
    do {
      try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    } catch {
      throw Failure("Could not create the worktree parent folder. Check its permissions.")
    }
    guard LocalRepositories.resolvedPath(parent.path) == parent.path else {
      throw Failure("The worktree parent resolves to a different folder. Check its path and refresh.")
    }
    guard mkdir(destination.path, 0o755) == 0 else {
      if errno == EEXIST {
        throw Failure("The destination already exists. Choose a branch with a different folder name.")
      }
      throw Failure("Could not reserve the destination. Check the parent folder’s permissions.")
    }
    var reservation = stat()
    guard lstat(destination.path, &reservation) == 0, reservation.st_mode & S_IFMT == S_IFDIR else {
      throw Failure("The destination changed. Check its path before trying again.")
    }
    return reservation
  }
}
