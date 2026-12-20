/// The environment Workspace's shells start with: the launch environment without another session's zmx variables,
/// without SwiftTerm's display-link switch, and without Workspace's own libmalloc tuning, which configure this app
/// rather than user shells, compilers, or coding agents started inside its terminals.
enum LocalShellEnvironment {
  static let excluded: Set<String> = [
    "ZMX_SESSION",
    "ZMX_SESSION_PREFIX",
    TerminalRenderer.displayLinkVariable,
    "MallocSpaceEfficient",
  ]

  static func filter(_ environment: [String: String]) -> [String: String] {
    environment.filter { !excluded.contains($0.key) }
  }
}
