import Darwin
import Foundation
import Observation
import Synchronization

/// Manages configured SSH repositories and read-only remote worktree discovery for Tamok Workspace.
@Observable
final class SSHWorktreeStore {
  static let shared = SSHWorktreeStore()
  static let defaultsKey = "workspace.sshWorktreeTargets.v1"

  private let defaults: UserDefaults?
  private(set) var targets: [SSHWorktreeTarget] = []
  private(set) var worktreesByTarget: [UUID: [DiscoveredSSHWorktree]] = [:]
  private(set) var loadingTargets: Set<UUID> = []
  private(set) var errorsByTarget: [UUID: String] = [:]

  init(defaults: UserDefaults? = .standard) {
    self.defaults = defaults
    if let data = defaults?.data(forKey: Self.defaultsKey),
       let decoded = try? JSONDecoder().decode([SSHWorktreeTarget].self, from: data)
    {
      targets = decoded
    }
  }

  func add(_ target: SSHWorktreeTarget) throws {
    try SSHWorktreeCommand.validate(target)
    targets.append(target)
    save()
  }

  func remove(id: UUID) {
    targets.removeAll { $0.id == id }
    worktreesByTarget.removeValue(forKey: id)
    loadingTargets.remove(id)
    errorsByTarget.removeValue(forKey: id)
    save()
  }

  func refresh(target: SSHWorktreeTarget) async {
    guard !loadingTargets.contains(target.id) else { return }
    loadingTargets.insert(target.id)
    errorsByTarget.removeValue(forKey: target.id)
    defer { loadingTargets.remove(target.id) }
    let result = await Self.discoverAsync(target: target)
    guard targets.contains(where: { $0.id == target.id }) else { return }
    switch result {
    case let .success(worktrees):
      worktreesByTarget[target.id] = worktrees
    case let .failure(error):
      errorsByTarget[target.id] = error.localizedDescription
    }
  }

  func loadConfiguredSSHHosts(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String] {
    let configURL = home.appendingPathComponent(".ssh/config")
    guard let data = try? Data(contentsOf: configURL),
          data.count <= 256 * 1024,
          let text = String(data: data, encoding: .utf8) else { return [] }
    return SSHWorktreeCommand.parseSSHConfigHosts(text)
  }

  private func save() {
    guard let defaults, let data = try? JSONEncoder().encode(targets) else { return }
    defaults.set(data, forKey: Self.defaultsKey)
  }

  @concurrent
  static func discoverAsync(target: SSHWorktreeTarget) async -> Result<[DiscoveredSSHWorktree], SSHWorktreeError> {
    discover(target: target)
  }

  nonisolated static func discover(target: SSHWorktreeTarget) -> Result<[DiscoveredSSHWorktree], SSHWorktreeError> {
    let arguments: [String]
    do {
      arguments = try SSHWorktreeCommand.discoveryArguments(for: target)
    } catch let error as SSHWorktreeError {
      return .failure(error)
    } catch {
      return .failure(.discoveryFailed(error.localizedDescription))
    }
    let output = runSSH(arguments: arguments, timeout: .seconds(8), maxBytes: 256 * 1024)
    guard output.status == 0 else {
      let raw = [output.stderr, output.stdout]
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .first { !$0.isEmpty } ?? "SSH discovery failed (exit \(output.status))."
      return .failure(.discoveryFailed(WorktreeDiffScrubber.scrubSingleLine(raw, limit: 200)))
    }
    let parsed = SSHWorktreeCommand.parseWorktreePorcelain(output.stdout)
    return .success(parsed)
  }

  private nonisolated struct SSHRunResult: Sendable {
    let status: Int32
    let stdout: String
    let stderr: String
  }

  private nonisolated static func runSSH(
    arguments: [String], timeout: Duration, maxBytes: Int
  ) -> SSHRunResult {
    let process = Process()
    let stdoutPipe = ProcessLaunch.pipe()
    let stderrPipe = ProcessLaunch.pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
    process.arguments = arguments
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe
    process.standardInput = FileHandle.nullDevice
    let keptKeys: Set = ["HOME", "USER", "LOGNAME", "PATH", "SSH_AUTH_SOCK", "TMPDIR"]
    process.environment = ProcessInfo.processInfo.environment.filter { keptKeys.contains($0.key) }
    let exited = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in exited.signal() }
    do { try process.run() } catch { return SSHRunResult(status: 127, stdout: "", stderr: error.localizedDescription) }
    let outBox = SSHPipeBox()
    let errBox = SSHPipeBox()
    let group = DispatchGroup()
    drain(pipe: stdoutPipe, limit: maxBytes, into: outBox, group: group)
    drain(pipe: stderrPipe, limit: 32 * 1024, into: errBox, group: group)
    let ms = max(1000, Int(timeout.components.seconds * 1000))
    guard exited.wait(timeout: .now() + .milliseconds(ms)) == .success else {
      process.terminate()
      _ = exited.wait(timeout: .now() + .milliseconds(500))
      return SSHRunResult(
        status: 124, stdout: "", stderr: "SSH timed out. Verify the host is reachable and key auth is configured."
      )
    }
    _ = group.wait(timeout: .now() + .seconds(1))
    return SSHRunResult(status: process.terminationStatus, stdout: outBox.utf8String(), stderr: errBox.utf8String())
  }

  private nonisolated static func drain(pipe: Pipe, limit: Int, into box: SSHPipeBox, group: DispatchGroup) {
    group.enter()
    DispatchQueue.global(qos: .userInitiated).async {
      let data = (try? pipe.fileHandleForReading.read(upToCount: limit)) ?? Data()
      box.set(data)
      group.leave()
    }
  }
}

private final nonisolated class SSHPipeBox: Sendable {
  private let storage = Mutex(Data())

  func set(_ value: Data) {
    storage.withLock { $0 = value }
  }

  func utf8String() -> String {
    storage.withLock { String(data: $0, encoding: .utf8) ?? "" }
  }
}
