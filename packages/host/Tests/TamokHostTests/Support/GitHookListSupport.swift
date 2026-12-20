import Foundation

/// Probes whether `/usr/bin/git` supports `git hook list` (required by `WorktreeWriter` to verify the destination
/// branch atomically during phone-initiated commits). Returns `true` on macOS / Git 2.54+, `false` on older distro
/// Git builds such as Ubuntu 24.04's Git 2.43.
enum GitHookListSupport {
  static let isAvailable: Bool = {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["hook", "-h"]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    let err = Pipe()
    process.standardError = err
    guard (try? process.run()) != nil else { return false }
    let text = String(bytes: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    process.waitUntilExit()
    return text.contains("git hook list")
  }()
}
