#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol
#if canImport(LightweightCodeRequirements)
  import LightweightCodeRequirements
#endif
#if canImport(Security)
  import Security
#endif

/// Both paths come from the operator. The client can only confirm the exact shell advertised by this host.
struct KeeperStart: Equatable, Sendable {
  let executable: String
  let shell: String
  static let unavailable = WireError(code: .notSupported, message: "Managed shell start is unavailable.")

  static let resumeExecFailed = WireError(code: .adapterFailed, message: "The saved program could not be started.")

  var verifiedCodeHash: Data? {
    #if canImport(Security)
      let url = URL(fileURLWithPath: executable)
      var info = stat()
      var binary: SecStaticCode?
      var host: SecCode?
      var signingInfo: CFDictionary?
      let offline = SecCSFlags.noNetworkAccess
      guard ["/bin/bash", "/bin/zsh"].contains(shell), access(shell, X_OK) == 0, executable.hasPrefix("/"),
            KeeperDirectory(path: url.deletingLastPathComponent().path).isAvailable,
            lstat(executable, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o022 == 0,
            info.st_uid == geteuid(), access(executable, X_OK) == 0,
            // One policy for both: the team's Apple Development or Developer ID signature, whichever signed the host.
            let expected = KeeperSigning.requirement(identifier: KeeperSigning.keeperIdentifier),
            SecStaticCodeCreateWithPath(url as CFURL, [], &binary) == errSecSuccess, let binary,
            SecStaticCodeCheckValidity(binary, offline, expected) == errSecSuccess,
            let expectedHost = KeeperSigning.requirement(identifier: KeeperSigning.hostIdentifier),
            SecCodeCopySelf([], &host) == errSecSuccess, let host,
            SecCodeCheckValidity(host, offline, expectedHost) == errSecSuccess, HardenedRuntime.isEnforced(on: host),
            SecCodeCopySigningInformation(binary, [], &signingInfo) == errSecSuccess else { return nil }
      return (signingInfo as? [String: Any])?[kSecCodeInfoUnique as String] as? Data
    #else
      return nil
    #endif
  }

  func launch(
    directory: KeeperDirectory,
    cwd: String,
    device: String,
    requestId: String,
    resume: KeeperResumeRecord? = nil,
    automatic: Bool = false
  ) throws -> String {
    guard let hash = verifiedCodeHash else { throw Self.unavailable }
    let process = Process()
    #if canImport(LightweightCodeRequirements)
      process.launchRequirement = try .allOf { CodeDirectoryHash(hash) }
    #else
      _ = hash
    #endif
    let root = URL(fileURLWithPath: directory.path)
    let name = try Self.reserve(in: root, device: device, requestId: requestId)
    let session = root.appending(path: name)
    guard mkdir(session.path, 0o700) == 0 else { throw Self.unavailable }
    process.executableURL = URL(fileURLWithPath: executable)
    process.currentDirectoryURL = session
    process.arguments = ["--managed-shell", shell, cwd]
    process.environment = Self.keeperEnvironment(ProcessInfo.processInfo.environment)
    if let resume {
      let marker = session.appending(path: automatic ? "resume.automatic" : "resume.tap")
      let fd = open(marker.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
      guard fd >= 0 else { throw Self.unavailable }
      close(fd)
      process.environment?["TAMOK_KEEPER_RESUME_HOME"] = resume.home
      process.environment?["TAMOK_KEEPER_RESUME_IDENTITIES"] =
        "\(resume.folderDevice) \(resume.folderInode) \(resume.binaryDevice) \(resume.binaryInode)"
      process.arguments = ["--resume", cwd, resume.executable] + resume.argv
    }
    process.standardInput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    let ready = Pipe()
    process.standardOutput = ready
    do { try process.run() } catch {
      rmdir(session.path)
      throw Self.unavailable
    }
    // One byte after the child's successful exec. The keeper closes stdout before entering the viewer loop.
    let output = ready.fileHandleForReading.fileDescriptor
    var event = pollfd(fd: output, events: Int16(POLLIN), revents: 0)
    var byte: UInt8 = 0
    guard poll(&event, 1, 3000) == 1, read(output, &byte, 1) == 1, byte == 1 else {
      if resume != nil, byte == 70 {
        throw Self.resumeExecFailed
      }
      rmdir(session.path) // succeeds only for an empty failed launch
      throw WireError(code: .adapterFailed, message: "Shell creation was not confirmed. Check the session list.")
    }
    return name
  }

  /// Launches a coding agent inside a new Rosta (`tamok-keeper`) session directory under `directoryPath`.
  /// Writes `meta.json` before spawning so Tamok Workspace's external Rosta discovery surfaces the tab in the
  /// matching repository or folder automatically.
  func launchAgent(directoryPath: String, launch: AgentLaunch) throws -> String {
    guard let hash = verifiedCodeHash else { throw Self.unavailable }
    let root = URL(fileURLWithPath: directoryPath, isDirectory: true)
    let name = "r-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(10).lowercased()
    let session = root.appending(path: name, directoryHint: .isDirectory)
    guard mkdir(session.path, 0o700) == 0 else { throw Self.unavailable }
    let meta = RostaMetadata.SessionMeta(
      cwd: launch.cwd,
      shell: shell,
      createdAt: ISO8601DateFormatter().string(from: Date()),
      command: URL(fileURLWithPath: launch.executable).lastPathComponent
    )
    try? RostaMetadata.writePrivateJSON(meta, in: session.path, file: "meta.json")
    let process = Process()
    #if canImport(LightweightCodeRequirements)
      process.launchRequirement = try .allOf { CodeDirectoryHash(hash) }
    #else
      _ = hash
    #endif
    process.executableURL = URL(fileURLWithPath: executable)
    process.currentDirectoryURL = session
    process.arguments = ["--managed-shell", shell, launch.cwd, "--"] + launch.argv
    var env = Self.keeperEnvironment(ProcessInfo.processInfo.environment)
    env["TAMOK_WORKTREE_PATH"] = launch.cwd
    process.environment = env
    process.standardInput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    let ready = Pipe()
    process.standardOutput = ready
    do { try process.run() } catch {
      try? FileManager.default.removeItem(at: session)
      throw Self.unavailable
    }
    let output = ready.fileHandleForReading.fileDescriptor
    var event = pollfd(fd: output, events: Int16(POLLIN), revents: 0)
    var byte: UInt8 = 0
    guard poll(&event, 1, 3000) == 1, read(output, &byte, 1) == 1, byte == 1 else {
      try? FileManager.default.removeItem(at: session)
      throw WireError(code: .adapterFailed, message: "Agent start was not confirmed. Check the session list.")
    }
    return name
  }

  /// How the system allocator runs in a keeper (TAM-145): one magazine and its space-efficient mode, with
  /// libdispatch taking its continuations from it as it does by default. A keeper calls the allocator at start
  /// and in a peer check, never while it relays keys or output. The settings take about 0.4 MiB off every
  /// session and 1.7 MiB off one that has granted the keyboard many times. The shell gets none of them: the
  /// keeper builds its environment.
  static let allocatorSettings = [
    "MallocMaxMagazines": "1", "MallocSpaceEfficient": "1", "LIBDISPATCH_CONTINUATION_ALLOCATOR": "0",
  ]

  /// What a keeper inherits from the host: its history settings, worktree path variables, and the user's own
  /// locale and `ZDOTDIR` for the login shell it starts (TAM-172). The keeper builds the rest of the shell's
  /// environment.
  static func keeperEnvironment(_ host: [String: String]) -> [String: String] {
    let names: Set = [
      "TAMOK_KEEPER_HISTORY_ROOT", "TAMOK_KEEPER_HISTORY_BYTES",
      "TAMOK_WORKTREE_PATH", "TAMOK_ROOT_PATH",
      "LANG", "ZDOTDIR",
    ]
    return host.filter { key, _ in names.contains(key) || key.hasPrefix("LC_") }
      .merging(allocatorSettings) { _, setting in setting }
  }

  static func reserve(in root: URL, device: String, requestId: String) throws -> String {
    // Reserve before spawn. A crash at any later point leaves a tombstone across reconnect, eviction and restart.
    let digest = SHA256.hash(data: Data((device + "\0" + requestId).utf8)).map { String(format: "%02x", $0) }.joined()
    let name = "s-" + digest.prefix(24)
    let records = root.appending(path: ".starts")
    guard mkdir(records.path, 0o700) == 0 || errno == EEXIST, KeeperDirectory(path: records.path).isAvailable else {
      throw unavailable
    }
    let fd = open(records.appending(path: digest).path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else {
      throw WireError(code: .refused, message: "This start could not be reserved. Check the session list.")
    }
    close(fd)
    return name
  }
}

extension KeeperSource: ManagedShellStarting {
  var hasLaunchCapacity: Bool {
    let socketBytes = directory.path.utf8.count + "/s-".utf8.count + 24 + "/keeper.v1".utf8.count
    guard socketBytes < MemoryLayout.size(ofValue: sockaddr_un().sun_path),
          let endpoints = directory.scan(reservingEntries: 2) else { return false }
    return endpoints.count < KeeperDirectory.defaultMaxEndpoints
  }

  func availableShell() -> String? {
    guard let shellStart, hasLaunchCapacity, shellStart.verifiedCodeHash != nil else { return nil }
    return shellStart.shell
  }

  func startShell(cwd: String, shell: String, device: String, requestId: String) throws -> String {
    guard let shellStart, shellStart.shell == shell,
          let root = directory.openRoot() else { throw KeeperStart.unavailable }
    defer { close(root) }
    // Overlapping host versions share the same discovery cap while each owns its own adapter actor.
    guard flock(root, LOCK_EX | LOCK_NB) == 0, hasLaunchCapacity else { throw KeeperStart.unavailable }
    let name = try shellStart.launch(directory: directory, cwd: cwd, device: device, requestId: requestId)
    try observeStartedShell(name)
    return name
  }
}
