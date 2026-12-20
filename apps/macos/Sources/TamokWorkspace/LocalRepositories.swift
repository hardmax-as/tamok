import Darwin
import Foundation
import TamokProtocol

/// Only direct children of the development directory and folders chosen in the panel are inspected.
nonisolated enum LocalRepositories {
  @concurrent static func read(
    development: URL, added: [String], selection: String, hidden: Set<String> = []
  ) async -> [RepoEntry] {
    let fm = FileManager.default
    let children = (try? fm.contentsOfDirectory(
      at: development, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
    )) ?? []
    let hiddenResolved = Set(hidden.map(resolvedPath))
    var repos: [String: RepoEntry] = [:]
    let discovered = children.filter { fm.fileExists(atPath: $0.appending(path: ".git").path) }.map(\.path)
    for folder in (added + discovered).prefix(WireLimits.maxRepos) {
      guard directoryExists(folder) else { continue }
      let resolved = resolvedPath(folder)
      guard !hiddenResolved.contains(resolved) else { continue }
      let url = URL(fileURLWithPath: resolved)
      if repos[url.path] != nil {
        continue
      }
      let bytes = LocalCommand.read("/usr/bin/git", [
        "--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null",
        "-C", url.path, "worktree", "list", "--porcelain", "-z",
      ])
      let trees = bytes.map { worktrees($0, selection: selection) } ?? []
      if let main = trees.first {
        guard !hiddenResolved.contains(resolvedPath(main.path)) else { continue }
        repos[main.path] = RepoEntry(
          id: main.path, name: URL(fileURLWithPath: main.path).lastPathComponent, kind: .git, worktrees: trees
        )
      }
      // Choosing a subdirectory explicitly keeps its exact cwd available.
      if trees.allSatisfy({ $0.path != url.path }), added.contains(folder) {
        repos[url.path] = RepoEntry(id: url.path, name: url.lastPathComponent, kind: .folder)
      }
    }
    return repos.values.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
  }

  /// Match Git's physical path even for macOS aliases such as /tmp and /var.
  static func resolvedPath(_ path: String) -> String {
    guard let resolved = realpath(path, nil) else { return path }
    defer { free(resolved) }
    return String(cString: resolved)
  }

  static func directoryExists(_ path: String) -> Bool {
    var isDirectory: ObjCBool = false
    return path.hasPrefix("/") && FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
      && isDirectory.boolValue
  }

  static func worktrees(
    _ data: Data,
    selection: String,
    limit: Int = WireLimits.maxWorktreesPerRepo
  ) -> [WorktreeEntry] {
    var result: [WorktreeEntry] = []
    var path: String?
    var branch: String?
    var skip = false
    for field in data.split(separator: 0, omittingEmptySubsequences: false) {
      if field.isEmpty {
        // The selected checkout can sort beyond the normal sidebar limit after creation or on reopen.
        if !skip, let path, result.count < limit || path == selection, directoryExists(path) {
          result.append(WorktreeEntry(path: path, branch: branch, isMain: result.isEmpty))
        }
        path = nil
        branch = nil
        skip = false
      } else if let value = String(bytes: field, encoding: .utf8) {
        if value.hasPrefix("worktree ") {
          path = String(value.dropFirst(9))
        } else if value.hasPrefix("branch refs/heads/") {
          branch = String(value.dropFirst("branch refs/heads/".count))
        } else if value == "bare" || value.hasPrefix("prunable") {
          skip = true
        }
      }
    }
    return result
  }
}

/// Fixed, read-only tool invocations. Drop partial results on overflow, timeout or failure.
nonisolated enum LocalCommand {
  static func read(
    _ binary: String, _ arguments: [String], environment: [String: String]? = nil,
    currentDirectory: String? = nil, timeout: Duration = .seconds(3), maxBytes: Int = 256 * 1024,
    allowPostEOFExitTimeout: Bool = false
  ) -> Data? {
    let process = Process()
    // A terminal forked while a plain pipe is open would keep its write end, and this read would never see EOF.
    let pipe = ProcessLaunch.pipe()
    process.executableURL = URL(fileURLWithPath: binary)
    process.arguments = arguments
    process.environment = environment
    process.currentDirectoryURL = currentDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }
    process.standardOutput = pipe
    process.standardInput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    let exited = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in exited.signal() }
    do { try process.run() } catch { return nil }
    try? pipe.fileHandleForWriting.close()
    defer {
      if process.isRunning {
        process.terminate()
      }
    }
    var result = Data()
    var bytes = [UInt8](repeating: 0, count: 8192)
    var descriptor = pollfd(fd: pipe.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline, result.count <= maxBytes {
      let ready = poll(&descriptor, 1, 100)
      if ready == 0 || (ready < 0 && errno == EINTR) {
        continue
      }
      guard ready > 0 else { return nil }
      let count = Darwin.read(descriptor.fd, &bytes, bytes.count)
      guard count >= 0 else { return nil }
      if count == 0 {
        let remaining = deadline - ContinuousClock.now
        let remainingMs = max(
          200,
          Int(remaining.components.seconds) * 1000 + Int(remaining.components.attoseconds / 1_000_000_000_000_000)
        )
        if exited.wait(timeout: .now() + .milliseconds(remainingMs)) == .success {
          return process.terminationStatus == 0 ? result : nil
        }
        return (allowPostEOFExitTimeout && !result.isEmpty) ? result : nil
      }
      result.append(contentsOf: bytes.prefix(count))
    }
    return nil
  }
}

nonisolated enum LocalHostHealth {
  private struct Configuration: Decodable { var port: Int? }
  private struct Health: Decodable { var status: String; var protocolVersion: Int }

  @concurrent static func reachable(directory: URL) async -> Bool {
    let config = directory.appending(path: "config.json")
    var port = 47800
    if FileManager.default.fileExists(atPath: config.path) {
      guard let handle = try? FileHandle(forReadingFrom: config) else { return false }
      defer { try? handle.close() }
      guard let bytes = try? handle.read(upToCount: 65537), bytes.count <= 65536,
            let value = try? JSONDecoder().decode(Configuration.self, from: bytes) else { return false }
      port = value.port ?? port
    }
    return reachable(port: port)
  }

  static func reachable(port: Int) -> Bool {
    guard (1 ... 65535).contains(port), let bytes = LocalCommand.read("/usr/bin/curl", [
      "-q", "--noproxy", "*", "--max-time", "2", "--max-filesize", "4096", "--fail", "--silent",
      "http://127.0.0.1:\(port)/v1/health",
    ]), let health = try? JSONDecoder().decode(Health.self, from: bytes) else { return false }
    return health.status == "ok" && health.protocolVersion > 0
  }
}

extension LocalWorkspace {
  var selectedRepository: RepoEntry? {
    repository(forCheckout: folder)
  }

  func repository(forCheckout path: String) -> RepoEntry? {
    repos.first { repo in
      repo.kind == .git && repo.worktrees?.contains { $0.path == path } == true
    }
  }
}
