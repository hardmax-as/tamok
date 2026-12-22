import Foundation

/// The complete environment of every git the host runs: discovery, reads and mutations.
///
/// Nothing else comes from the host's own environment. A `GIT_DIR`, `GIT_WORK_TREE`, `GIT_INDEX_FILE`,
/// `GIT_COMMON_DIR`, `GIT_CONFIG_*` or similar variable in the environment tamok-host was started from can
/// therefore never point git at another repository, index or configuration than the selected worktree's.
/// The user's home, identity, search path and agents are kept, so their own git config, commit signing and
/// push credentials work as they set them up.
enum GitEnvironment {
  /// The host variables a git child keeps. `DEVELOPER_DIR` names the Xcode whose git `/usr/bin/git` runs, as `PATH`
  /// would. Without it that shim looks the Xcode up itself: over 40 s the first time on a busy hosted CI Mac, and a
  /// lookup stopped at `GitCommand.readTimeout` leaves no cached answer for the next read. One that names a missing
  /// folder is dropped, because the shim then fails instead of falling back to the selected Xcode.
  static let kept: Set<String> = [
    "HOME", "USER", "LOGNAME", "PATH", "SHELL", "TMPDIR", "SSH_AUTH_SOCK", "GNUPGHOME", "GPG_AGENT_INFO",
    "DEVELOPER_DIR", "__CF_USER_TEXT_ENCODING",
  ]

  /// `kept` variables from `host`, with `controls` over them.
  static func make(
    _ controls: [String: String], host: [String: String] = ProcessInfo.processInfo.environment
  ) -> [String: String] {
    var environment = host.filter { kept.contains($0.key) }
    if let xcode = environment["DEVELOPER_DIR"], !FileManager.default.fileExists(atPath: xcode) {
      environment["DEVELOPER_DIR"] = nil
    }
    return environment.merging(controls) { _, control in control }
  }
}
