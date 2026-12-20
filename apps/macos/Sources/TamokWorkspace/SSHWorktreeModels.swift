import Foundation

/// A configured remote Git repository reachable via the system `/usr/bin/ssh` client and `~/.ssh/config`.
/// Stores no credentials, keys, or passwords.
nonisolated struct SSHWorktreeTarget: Identifiable, Codable, Equatable, Hashable, Sendable {
  let id: UUID
  var host: String
  var remotePath: String
  var label: String?
  var port: Int?

  init(id: UUID = UUID(), host: String, remotePath: String, label: String? = nil, port: Int? = nil) {
    self.id = id
    self.host = host
    self.remotePath = remotePath
    self.label = label
    self.port = port
  }

  var displayTitle: String {
    if let label = label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
      return label
    }
    let repoName = URL(fileURLWithPath: remotePath).lastPathComponent
    return repoName.isEmpty || repoName == "/" ? host : "\(repoName) (\(host))"
  }
}

/// One Git worktree discovered on a remote SSH host via `git worktree list --porcelain`.
nonisolated struct DiscoveredSSHWorktree: Identifiable, Equatable, Hashable, Sendable {
  var id: String {
    path
  }

  let path: String
  let branch: String?
  let isBare: Bool
  let isDetached: Bool

  var displayName: String {
    if let branch, !branch.isEmpty {
      return branch
    }
    if isBare {
      return "(bare)"
    }
    let last = URL(fileURLWithPath: path).lastPathComponent
    return isDetached ? "\(last) (detached)" : last
  }
}

nonisolated enum SSHWorktreeError: LocalizedError, Equatable, Sendable {
  case invalidHost
  case invalidPath
  case invalidPort
  case discoveryFailed(String)

  var errorDescription: String? {
    switch self {
    case .invalidHost: "Enter a valid SSH host or ~/.ssh/config alias."
    case .invalidPath: "Enter a valid remote repository path."
    case .invalidPort: "SSH port must be between 1 and 65535."
    case let .discoveryFailed(detail): detail
    }
  }
}

/// Safe argument builders and parsers for direct SSH worktrees.
nonisolated enum SSHWorktreeCommand {
  static func isValidHost(_ host: String) -> Bool {
    guard !host.isEmpty, host.utf8.count <= 253, !host.hasPrefix("-") else { return false }
    return host.unicodeScalars.allSatisfy { scalar in
      (scalar.value >= 48 && scalar.value <= 57) // 0-9
        || (scalar.value >= 65 && scalar.value <= 90) // A-Z
        || (scalar.value >= 97 && scalar.value <= 122) // a-z
        || "._@:-".unicodeScalars.contains(scalar)
    }
  }

  static func isValidRemotePath(_ path: String) -> Bool {
    guard !path.isEmpty, path.utf8.count <= 1024, !path.hasPrefix("-") else { return false }
    return path.utf8.allSatisfy { $0 >= 32 && $0 != 127 }
  }

  static func isValidPort(_ port: Int?) -> Bool {
    guard let port else { return true }
    return (1 ... 65535).contains(port)
  }

  static func validate(_ target: SSHWorktreeTarget) throws {
    guard isValidHost(target.host) else { throw SSHWorktreeError.invalidHost }
    guard isValidRemotePath(target.remotePath) else { throw SSHWorktreeError.invalidPath }
    guard isValidPort(target.port) else { throw SSHWorktreeError.invalidPort }
  }

  /// POSIX single-quote escaping, preserving leading `~/` expansion safely for remote home paths.
  static func remoteQuotedPath(_ path: String) -> String {
    if path == "~" {
      return "~"
    }
    if path.hasPrefix("~/") {
      let rest = String(path.dropFirst(2))
      return "~/" + shellSingleQuote(rest)
    }
    return shellSingleQuote(path)
  }

  static func shellSingleQuote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }

  /// Read-only `ssh` arguments for `git worktree list --porcelain` with `BatchMode=yes` (never prompts for password).
  static func discoveryArguments(for target: SSHWorktreeTarget) throws -> [String] {
    try validate(target)
    var args = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=5"]
    if let port = target.port {
      args += ["-p", String(port)]
    }
    let quoted = remoteQuotedPath(target.remotePath)
    args += ["--", target.host, "git -C \(quoted) worktree list --porcelain"]
    return args
  }

  /// Interactive `ssh -t` script launched inside a local Tamok Rosta tab on explicit user click.
  static func interactiveShellScript(target: SSHWorktreeTarget, worktreePath: String) throws -> String {
    try validate(target)
    guard isValidRemotePath(worktreePath) else { throw SSHWorktreeError.invalidPath }
    var parts = ["exec", "/usr/bin/ssh", "-t"]
    if let port = target.port {
      parts += ["-p", String(port)]
    }
    let remote = "cd \(remoteQuotedPath(worktreePath)) && exec \"${SHELL:-/bin/sh}\" -l"
    parts += ["--", shellSingleQuote(target.host), shellSingleQuote(remote)]
    return parts.joined(separator: " ")
  }

  static func parseWorktreePorcelain(_ output: String) -> [DiscoveredSSHWorktree] {
    var result: [DiscoveredSSHWorktree] = []
    var currentPath: String?
    var currentBranch: String?
    var isBare = false
    var isDetached = false

    func flush() {
      guard let path = currentPath, !path.isEmpty else { return }
      result.append(DiscoveredSSHWorktree(path: path, branch: currentBranch, isBare: isBare, isDetached: isDetached))
      currentPath = nil
      currentBranch = nil
      isBare = false
      isDetached = false
    }

    for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
      let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
      if line.isEmpty {
        flush()
      } else if line.hasPrefix("worktree ") {
        flush()
        currentPath = String(line.dropFirst("worktree ".count))
      } else if line.hasPrefix("branch refs/heads/") {
        currentBranch = String(line.dropFirst("branch refs/heads/".count))
      } else if line.hasPrefix("branch ") {
        currentBranch = String(line.dropFirst("branch ".count))
      } else if line == "bare" {
        isBare = true
      } else if line == "detached" {
        isDetached = true
      }
    }
    flush()
    return result
  }

  /// Reads non-wildcard `Host` aliases from `~/.ssh/config` for quick selection (read-only).
  static func parseSSHConfigHosts(_ contents: String) -> [String] {
    var seen = Set<String>()
    var hosts: [String] = []
    for rawLine in contents.split(whereSeparator: \.isNewline) {
      let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
      guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
      let parts = trimmed.split(whereSeparator: \.isWhitespace)
      guard parts.count >= 2, parts[0].caseInsensitiveCompare("Host") == .orderedSame else { continue }
      for rawPattern in parts.dropFirst() {
        let token = String(rawPattern)
        if token.hasPrefix("#") {
          break
        }
        guard !token.contains("*"), !token.contains("?"), !token.hasPrefix("!"),
              isValidHost(token), seen.insert(token).inserted else { continue }
        hosts.append(token)
      }
    }
    return hosts
  }
}
