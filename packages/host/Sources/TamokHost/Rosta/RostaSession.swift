#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol

/// JSON schema for `rosta ls --json`.
struct RostaListEntry: Codable, Equatable, Sendable {
  let id: String
  let title: String
  let agent: String
  let state: String
  let cwd: String?
  let pid: Int32?
  let labels: [String: String]
  let hasHistory: Bool
}

struct RostaHistoryOptions: Equatable, Sendable {
  enum Format: Equatable, Sendable {
    case plain
    case vt
    case html
  }

  let screenOnly: Bool
  let scrollbackLines: Int?
  let format: Format
}

struct RostaSession {
  let directory: KeeperDirectory
  let endpoint: KeeperDirectory.Endpoint
  let row: SessionSummary
  let state: String
  let peer: Data
  let keeperPID: pid_t?
  let cwd: String?
  let labels: [String: String]

  var sessionDirectory: String {
    RostaMetadata.sessionDirectoryPath(root: directory.path, name: row.id)
  }

  static func open(_ endpoint: KeeperDirectory.Endpoint, name: String, directory: KeeperDirectory) async -> Self? {
    guard let watch = directory.connect(endpoint, name: name, request: .status),
          endpoint.ownsPeerDirectory(watch), let peer = KeeperDirectory.peerToken(watch)
    else { return nil }
    let pid = KeeperDirectory.peerPID(watch)
    defer { try? watch.close() }
    guard let status = await readStatusRow(watch), directory.contains(endpoint, name: name) else { return nil }
    let row = status.session(id: name, previous: nil, now: Date())
    let sessionDir = RostaMetadata.sessionDirectoryPath(root: directory.path, name: name)
    return Self(
      directory: directory,
      endpoint: endpoint,
      row: row,
      state: status.report?.state.rawValue ?? "unknown",
      peer: peer,
      keeperPID: pid,
      cwd: resolveSessionCwd(keeperPID: pid, sessionDir: sessionDir),
      labels: RostaMetadata.loadLabels(in: sessionDir)
    )
  }

  private static func readStatusRow(_ watch: FileHandle) async -> KeeperRow? {
    let deadline = ContinuousClock.now + .seconds(2)
    var pending: [UInt8] = []
    var buffer = [UInt8](repeating: 0, count: KeeperRow.maxBytes)
    while ContinuousClock.now < deadline {
      let count = PlatformC.read(watch.fileDescriptor, &buffer, buffer.count)
      if count < 0, errno == EAGAIN || errno == EINTR {
        try? await Task.sleep(for: .milliseconds(5))
        continue
      }
      guard count > 0 else { return nil }
      let rowBytes = buffer.prefix(count).prefix { $0 != 10 }
      guard pending.count + rowBytes.count < KeeperRow.maxBytes else { return nil }
      pending += rowBytes
      if rowBytes.count < count {
        return try? KeeperRow(bytes: pending)
      }
    }
    return nil
  }

  static func resolveSessionCwd(keeperPID: pid_t?, sessionDir: String) -> String? {
    if let keeperPID, let live = liveChildCwd(keeperPID: keeperPID) {
      return live
    }
    return RostaMetadata.readPrivateJSON(RostaMetadata.SessionMeta.self, in: sessionDir, file: "meta.json")?.cwd
  }

  static func liveChildCwd(keeperPID: pid_t) -> String? {
    #if os(macOS)
      var children = [pid_t](repeating: 0, count: 16)
      // `proc_listchildpids` returns the number of PIDs written (not byte count).
      let pidCount = Int(proc_listchildpids(keeperPID, &children, Int32(children.count * MemoryLayout<pid_t>.stride)))
      guard pidCount > 0 else { return nil }
      for child in children.prefix(min(pidCount, children.count)) where child > 0 {
        if let path = processCwd(pid: child) {
          return path
        }
      }
      return nil
    #elseif os(Linux)
      let childrenPath = "/proc/\(keeperPID)/task/\(keeperPID)/children"
      guard let data = LinuxProcessTable.readBoundedFile(childrenPath, limit: 4096),
            let text = String(data: data, encoding: .utf8)
      else { return nil }
      for token in text.split(whereSeparator: \.isWhitespace) {
        if let child = Int32(token), child > 0,
           let path = LinuxProcessTable.readLink("/proc/\(child)/cwd"), path.hasPrefix("/")
        {
          return path
        }
      }
      return nil
    #else
      return nil
    #endif
  }

  #if os(macOS)
    private static func processCwd(pid: pid_t) -> String? {
      var info = proc_vnodepathinfo()
      let size = Int32(MemoryLayout.size(ofValue: info))
      guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
      let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) {
        String(bytes: $0.prefix { $0 != 0 }, encoding: .utf8)
      }
      guard let path, path.hasPrefix("/") else { return nil }
      return path
    }
  #endif

  static func listAll(
    _ endpoints: [String: KeeperDirectory.Endpoint],
    directory: KeeperDirectory
  ) async -> [RostaSession] {
    await withTaskGroup(of: RostaSession?.self) { group in
      for (name, endpoint) in endpoints {
        group.addTask { await RostaSession.open(endpoint, name: name, directory: directory) }
      }
      var rows: [RostaSession] = []
      for await row in group {
        if let row {
          rows.append(row)
        }
      }
      return rows.sorted { $0.row.id < $1.row.id }
    }
  }

  func listEntry() -> RostaListEntry {
    RostaListEntry(
      id: row.id, title: row.title, agent: row.agent, state: state,
      cwd: cwd, pid: keeperPID, labels: labels, hasHistory: endpoint.hasHistory
    )
  }
}

extension RostaSession {
  func attach() async throws {
    let terminal = try RostaTerminal()
    let size = try terminal.dimensions()
    let claim = KeeperDirectory.Request.localAttach(columns: size[0], rows: size[1], peer: peer)
    guard let handle = directory.connect(endpoint, name: row.id, request: claim) else {
      throw RostaError("Session changed before attach.")
    }
    defer { try? handle.close() }
    switch await KeeperInput.receipt(handle) {
    case [1, 0x47, 0, 0]:
      RostaNativeAttach.tryExec(socketFD: handle.fileDescriptor, endpoint: endpoint, size: size, terminal: terminal)
      try terminal.run(handle.fileDescriptor, initialSize: size) { directory.contains(endpoint, name: row.id) }
    case [1, 0x42, 0, 0]:
      throw RostaError("Another viewer owns keyboard or size control.")
    default:
      throw RostaError("Attach refused. Check the rosta version and managed host signature.")
    }
  }

  /// Sends raw bytes to the session PTY without adding `\r` or bracketed paste.
  func sendRawBytes(_ data: Data) async throws {
    guard !data.isEmpty else { return }
    let chunkSize = 512
    var offset = 0
    while offset < data.count {
      if offset > 0 {
        try await Task.sleep(for: .milliseconds(15))
      }
      let end = min(data.count, offset + chunkSize)
      try await sendRawChunk(Array(data[offset ..< end]))
      offset = end
    }
  }

  private func sendRawChunk(_ chunk: [UInt8]) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while ContinuousClock.now < deadline {
      guard let handle = directory.connect(
        endpoint, name: row.id, request: .rawInput(length: chunk.count, peer: peer)
      ) else { throw RostaError("Session changed before send.") }
      defer { try? handle.close() }
      let grant = await KeeperInput.receipt(handle)
      if grant == nil {
        try await sendViaTransientKeyboardGrant(chunk)
        return
      }
      guard grant == [1, 0x47, 0, 0] else { throw RostaError("Send refused by session.") }
      try Self.writeAllSocket(chunk, to: handle.fileDescriptor)
      switch await KeeperInput.receipt(handle) {
      case [1, 0x54, 0, 0]: return
      case [1, 0x46, 0, 0]: try await Task.sleep(for: .milliseconds(10))
      default: throw RostaError("Send delivery was not confirmed by session.")
      }
    }
    throw RostaError("Timed out writing to session PTY.")
  }

  private func sendViaTransientKeyboardGrant(_ chunk: [UInt8]) async throws {
    guard let handle = directory.connect(
      endpoint, name: row.id, request: .keyboardClaim(peer: peer, notify: false)
    ) else { throw RostaError("Session changed before send.") }
    defer { try? handle.close() }
    switch await KeeperInput.receipt(handle) {
    case [1, 0x47, 0, 0]:
      let header: [UInt8] = [1, 0x49, UInt8(chunk.count >> 8), UInt8(truncatingIfNeeded: chunk.count)]
      try Self.writeAllSocket(header + chunk, to: handle.fileDescriptor)
    case [1, 0x42, 0, 0]:
      throw RostaError("Another viewer owns keyboard control; upgrade tamok-keeper for concurrent send.")
    default:
      throw RostaError("Send refused. Check the rosta version and managed host signature.")
    }
  }

  /// Injects display-only text into the session's virtual terminal and viewers without writing to PTY stdin.
  func displayPrint(_ data: Data) async throws {
    guard !data.isEmpty else { return }
    let chunkSize = 8192
    var offset = 0
    while offset < data.count {
      let end = min(data.count, offset + chunkSize)
      let chunk = Array(data[offset ..< end])
      guard let handle = directory.connect(
        endpoint, name: row.id, request: .displayPrint(length: chunk.count, peer: peer)
      ) else { throw RostaError("Session changed before print.") }
      defer { try? handle.close() }
      guard await KeeperInput.receipt(handle) == [1, 0x47, 0, 0] else {
        throw RostaError("Print refused. Check the tamok-keeper version and host signature.")
      }
      try Self.writeAllSocket(chunk, to: handle.fileDescriptor)
      guard await KeeperInput.receipt(handle) == [1, 0x54, 0, 0] else {
        throw RostaError("Print was not acknowledged by session.")
      }
      offset = end
    }
  }

  /// Releases any active local controller attached to this session without killing the shell.
  func detachController() async throws {
    guard let handle = directory.connect(endpoint, name: row.id, request: .detachController(peer: peer)) else {
      throw RostaError("Session changed before detach.")
    }
    defer { try? handle.close() }
    guard await KeeperInput.receipt(handle) == [1, 0x54, 0, 0] else {
      throw RostaError("Detach refused. Check the tamok-keeper version and host signature.")
    }
  }

  /// Terminates the session's verified `tamok-keeper` process and removes its empty session directory.
  func terminate(force: Bool) async throws {
    guard let pid = keeperPID, pid > 0 else {
      throw RostaError("Cannot determine keeper PID for '\(row.id)'.")
    }
    guard Self.isOwnedKeeperProcess(pid: pid) else {
      throw RostaError("Refusing to signal process \(pid): not an owned tamok-keeper process.")
    }
    if PlatformC.kill(pid, force ? SIGKILL : SIGTERM) != 0, errno != ESRCH {
      throw RostaError("Failed to signal session '\(row.id)' (pid \(pid)).")
    }
    let deadline = ContinuousClock.now + .seconds(3)
    while ContinuousClock.now < deadline, !RostaCreate.isAbandonedSocket(endpoint.path) {
      try await Task.sleep(for: .milliseconds(20))
    }
    if !RostaCreate.isAbandonedSocket(endpoint.path) {
      throw RostaError("Session '\(row.id)' did not exit after signal. Retry with --force.")
    }
    RostaCreate.cleanupSessionDirectory(sessionDirectory)
  }

  private static let allowedKeeperNames: Set<String> = [
    "tamok-keeper", "rosta", "zig-keeper", "fixture-keeper",
  ]

  static func isOwnedKeeperProcess(pid: pid_t) -> Bool {
    guard pid > 0 else { return false }
    #if os(macOS)
      var info = proc_bsdinfo()
      let size = Int32(MemoryLayout.size(ofValue: info))
      guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_uid == geteuid() else { return false }
      if let livePath = PlatformProcess.procPidPath(pid: pid) {
        return allowedKeeperNames.contains(URL(fileURLWithPath: livePath).lastPathComponent)
      }
      // Keepers that survived an in-place Sparkle app upgrade lose their live vnode path (`proc_pidpath` returns 0).
      // Cross-check both the kernel exec image name (`pbi_name` / `pbi_comm`) and `KERN_PROCARGS2` exec path.
      let kernelName = bsdString(info.pbi_name)
      let kernelComm = bsdString(info.pbi_comm)
      guard allowedKeeperNames.contains(kernelName) || allowedKeeperNames.contains(kernelComm),
            let execPath = PlatformProcess.procArgsExecutablePath(pid: pid)
      else { return false }
      return allowedKeeperNames.contains(URL(fileURLWithPath: execPath).lastPathComponent)
    #elseif os(Linux)
      guard let uid = LinuxProcessTable.readUID(pid: pid), uid == geteuid(),
            let exe = PlatformProcess.executablePath(pid: pid) else { return false }
      let base = URL(fileURLWithPath: exe).lastPathComponent
      return allowedKeeperNames.contains(base)
    #else
      return false
    #endif
  }

  #if os(macOS)
    private static func bsdString(_ tuple: some Any) -> String {
      withUnsafeBytes(of: tuple) { raw in
        let bytes = raw.prefix { $0 != 0 }
        return String(bytes: bytes, encoding: .utf8) ?? ""
      }
    }
  #endif

  static func writeAllSocket(_ bytes: [UInt8], to fd: Int32) throws {
    try bytes.withUnsafeBytes { raw in
      guard let base = raw.baseAddress else { return }
      var offset = 0
      let deadline = ContinuousClock.now + .seconds(2)
      while offset < raw.count {
        guard ContinuousClock.now < deadline else { throw RostaError("Socket write timed out.") }
        let n = PlatformSocket.sendNoSignal(fd, base + offset, raw.count - offset)
        if n > 0 {
          offset += n
        } else if n < 0, errno == EAGAIN {
          var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
          _ = poll(&pfd, 1, 50)
        } else if n >= 0 || errno != EINTR {
          throw RostaError("Socket write failed.")
        }
      }
    }
  }
}
