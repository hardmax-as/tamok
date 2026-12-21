import Darwin
import Foundation
import TamokClient
import TamokProtocol

/// Bind a title and live agent mark to the foreground job on this particular saved terminal, including after PID reuse.
nonisolated struct LocalTitleProcess: Equatable, Sendable {
  let pid: Int32
  let started: TimeInterval
  let executable: String
  let agent: AgentIdentity.Mark?
  let resumedGeminiID: String?

  init(
    pid: Int32,
    started: TimeInterval,
    executable: String,
    agent: AgentIdentity.Mark? = nil,
    resumedGeminiID: String? = nil
  ) {
    self.pid = pid
    self.started = started
    self.executable = executable
    self.agent = agent
    self.resumedGeminiID = resumedGeminiID
  }

  private static func rawInfo(_ pid: Int32) -> proc_bsdinfo? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout.size(ofValue: info))
    guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
    return info
  }

  private static func info(_ pid: Int32) -> proc_bsdinfo? {
    guard let info = rawInfo(pid), info.pbi_uid == getuid() else { return nil }
    return info
  }

  private static func executablePath(of pid: Int32) -> String? {
    var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    guard pid > 0, proc_pidpath(pid, &path, UInt32(path.count)) > 0, let end = path.firstIndex(of: 0) else {
      return nil
    }
    return String(bytes: path[..<end].map(UInt8.init(bitPattern:)), encoding: .utf8)
  }

  /// The path the classifier names `pid` by: its executable's current path, else the exec path the kernel recorded
  /// when it started. Self-updating CLIs such as `agy` replace their binary in place, and `proc_pidpath` then fails
  /// with ENOENT for every process still running the old, unlinked file.
  static func executableIdentity(of pid: Int32) -> String? {
    executableIdentity(of: pid, recorded: nil)
  }

  /// `recorded` is the process's already-read `processArguments`, so its exec path costs no second read.
  private static func executableIdentity(
    of pid: Int32, recorded: (execPath: String?, arguments: [String])?
  ) -> String? {
    if let path = executablePath(of: pid) {
      return path
    }
    let execPath = (recorded ?? processArguments(of: pid))?.execPath
    return execPath?.hasPrefix("/") == true ? execPath : nil
  }

  /// Resolves `pid` when owned by the current user, or descends one step through `/usr/bin/login` to its
  /// user-owned controlling-TTY shell child (common in login-wrapped zmx sessions).
  static func resolveOwnedRootInfo(_ pid: Int32) -> proc_bsdinfo? {
    if let owned = info(pid) {
      return owned
    }
    guard executablePath(of: pid) == "/usr/bin/login" else { return nil }
    var children = [pid_t](repeating: 0, count: 16)
    let count = Int(proc_listchildpids(pid, &children, Int32(children.count * MemoryLayout<pid_t>.stride)))
    guard count > 0 else { return nil }
    for childPID in children.prefix(min(count, children.count)) where childPID > 0 {
      if let childInfo = info(childPID), childInfo.e_tdev != UInt32.max {
        return childInfo
      }
    }
    return nil
  }

  private init?(_ info: proc_bsdinfo) {
    pid = Int32(info.pbi_pid)
    started = Self.startTime(info)
    let recorded = Self.processArguments(of: pid)
    guard let executablePath = Self.executableIdentity(of: pid, recorded: recorded) else {
      return nil
    }
    var classified = Self.classify(executablePath: executablePath, arguments: recorded?.arguments)
    if classified.agent == .kimi, !Self.isKimiTUI(info, started: started) {
      classified = Classification(executable: "kimi-command", agent: nil, resumedGeminiID: nil)
    }
    executable = classified.executable
    agent = classified.agent
    resumedGeminiID = classified.resumedGeminiID
  }

  struct Classification: Equatable, Sendable {
    let executable: String
    let agent: AgentIdentity.Mark?
    let resumedGeminiID: String?
  }

  /// The kernel's own limit on argv plus environment (`kern.argmax`): a long interactive prompt still fits.
  static let maxProcessArgumentBytes = 1024 * 1024

  /// Inspect only argv of a process owned by the current user, with bounded buffer and argument counts.
  static func arguments(of pid: Int32) -> [String]? {
    processArguments(of: pid)?.arguments
  }

  /// `KERN_PROCARGS2`: argc, the exec path, then argv. Bounded by `maxProcessArgumentBytes` and 512 arguments.
  private static func processArguments(of pid: Int32) -> (execPath: String?, arguments: [String])? {
    var query = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&query, 3, nil, &size, nil, 0) == 0, (5 ... maxProcessArgumentBytes).contains(size) else { return nil }
    var bytes = [UInt8](repeating: 0, count: size)
    guard sysctl(&query, 3, &bytes, &size, nil, 0) == 0, size > 4 else { return nil }
    let count = bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
    guard (1 ... 512).contains(count), let end = bytes[4 ..< size].firstIndex(of: 0) else { return nil }
    let execPath = String(bytes: bytes[4 ..< end], encoding: .utf8)
    var args = bytes[(end + 1) ..< size].drop(while: { $0 == 0 })
    var result: [String] = []
    result.reserveCapacity(Int(count))
    for _ in 0 ..< count {
      guard let end = args.firstIndex(of: 0),
            let argument = String(bytes: args[..<end], encoding: .utf8) else { return nil }
      result.append(argument)
      args = args[(end + 1)...]
    }
    return (execPath, result)
  }

  var directoryPath: String? {
    var paths = proc_vnodepathinfo()
    let size = Int32(MemoryLayout.size(ofValue: paths))
    guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &paths, size) == size else { return nil }
    let path = withUnsafeBytes(of: &paths.pvi_cdir.vip_path) {
      String(bytes: $0.prefix { $0 != 0 }, encoding: .utf8)
    }
    guard let path, !path.isEmpty else { return nil }
    return path
  }

  var directoryName: String? {
    directoryPath.map { URL(filePath: $0).lastPathComponent }
  }

  private static func startTime(_ info: proc_bsdinfo) -> TimeInterval {
    Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
  }

  func foreground() -> Self? {
    guard let root = Self.info(pid), Self.startTime(root) == started, root.e_tdev != UInt32.max, root.e_tpgid > 0,
          let job = Self.info(Int32(bitPattern: root.e_tpgid)), job.e_tdev == root.e_tdev,
          job.pbi_pgid == root.e_tpgid, job.e_tpgid == root.e_tpgid else { return nil }
    return Self(job)
  }

  /// List a private hard link to the already verified socket. Other sessions never enter this probe.
  @concurrent static func root(
    name: String, socket: SocketIdentity, backend: ZmxInstallation, environment: [String: String]
  ) async -> Self? {
    let directory = backend.directory.appending(path: ".p-" + String(UUID().uuidString.prefix(8)))
    guard (try? FileManager.default.createDirectory(
      at: directory,
      withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700]
    )) != nil else { return nil }
    defer { try? FileManager.default.removeItem(at: directory) }
    let link = directory.appending(path: "t")
    guard Darwin.link(backend.directory.appending(path: name).path, link.path) == 0,
          SocketIdentity(link.path) == socket else { return nil }
    var env = environment
    env["ZMX_DIR"] = directory.path
    guard let pid = listedChild(named: name, executable: backend.executable, environment: env),
          let info = resolveOwnedRootInfo(pid) else { return nil }
    return Self(info)
  }

  /// Resolves the controlling-TTY child process of a live Tamok Rosta keeper using pure Darwin syscalls
  /// (no subprocesses): verifies socket identity, reads kernel-verified peer PID + UID via `LOCAL_PEERPID`
  /// and `getpeereid`, then locates the direct child attached to the keeper's PTY (`e_tdev != UInt32.max`).
  @concurrent static func rostaRoot(
    name: String, socket: SocketIdentity, rosta: RostaInstallation
  ) async -> Self? {
    rostaRoot(socketPath: rosta.socketPath(for: name), expectedIdentity: socket)
  }

  static func rostaRoot(socketPath: String, expectedIdentity: SocketIdentity) -> Self? {
    guard SocketIdentity(socketPath) == expectedIdentity,
          let keeperPID = peerKeeperPID(socketPath: socketPath),
          let childInfo = controllingTTYChild(of: keeperPID)
    else { return nil }
    return Self(childInfo)
  }

  private static func peerKeeperPID(socketPath: String) -> pid_t? {
    var address = sockaddr_un()
    let bytes = socketPath.utf8
    guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }

    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return nil }

    let connected = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    if connected != 0 {
      guard errno == EINPROGRESS else { return nil }
      var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
      guard poll(&pfd, 1, 200) > 0, (pfd.revents & Int16(POLLOUT)) != 0 else { return nil }
      var socketError: Int32 = 0
      var errorSize = socklen_t(MemoryLayout.size(ofValue: socketError))
      guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &errorSize) == 0, socketError == 0 else {
        return nil
      }
    }

    var uid: uid_t = 0
    var gid: gid_t = 0
    var keeperPID: pid_t = 0
    var pidSize = socklen_t(MemoryLayout.size(ofValue: keeperPID))
    guard getpeereid(fd, &uid, &gid) == 0, uid == getuid(),
          getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &keeperPID, &pidSize) == 0, keeperPID > 0
    else { return nil }
    return keeperPID
  }

  private static func controllingTTYChild(of keeperPID: pid_t) -> proc_bsdinfo? {
    var children = [pid_t](repeating: 0, count: 32)
    // `proc_listchildpids` returns the number of PIDs written (not byte count).
    let count = Int(proc_listchildpids(keeperPID, &children, Int32(children.count * MemoryLayout<pid_t>.stride)))
    guard count > 0 else { return nil }
    for childPID in children.prefix(min(count, children.count)) where childPID > 0 {
      if let childInfo = resolveOwnedRootInfo(childPID), childInfo.e_tdev != UInt32.max {
        return childInfo
      }
    }
    return nil
  }

  /// Both supported CLIs read Info from the daemon for a healthy ls row. A socket alone is insufficient.
  static func listedChild(named name: String, executable: String, environment: [String: String]) -> Int32? {
    guard let bytes = LocalCommand.read(executable, ["ls"], environment: environment),
          let lines = String(data: bytes, encoding: .utf8)?.split(separator: "\n"), lines.count == 1,
          let line = lines.first else { return nil }
    let fields = line.drop(while: { $0 == " " }).split(separator: "\t")
    guard fields.count >= 3, fields[0] == "name=t" || fields[0] == "name=" + name,
          fields[1].hasPrefix("pid="), let pid = Int32(fields[1].dropFirst(4)), pid > 0,
          !fields.contains(where: { $0.hasPrefix("err=") }) else { return nil }
    return pid
  }

  /// Parses multi-line `zmx ls` output into a map of healthy session names to child PIDs.
  static func listedChildren(from output: String) -> [String: Int32] {
    var result: [String: Int32] = [:]
    for line in output.split(separator: "\n") {
      let fields = line.drop(while: { $0 == " " }).split(separator: "\t")
      guard fields.count >= 3, fields[0].hasPrefix("name="), fields[1].hasPrefix("pid="),
            let pid = Int32(fields[1].dropFirst(4)), pid > 0,
            !fields.contains(where: { $0.hasPrefix("err=") }) else { continue }
      let name = String(fields[0].dropFirst(5))
      if !name.isEmpty {
        result[name] = pid
      }
    }
    return result
  }
}

extension LocalTitleProcess {
  struct SocketProbeTarget: Sendable {
    let id: UUID
    let name: String
    let socket: SocketIdentity
  }

  struct BackgroundProbe: Equatable, Sendable {
    let agent: AgentIdentity.Mark?
    let title: String?
  }

  /// Probes live foreground agents and conversation titles for unmounted Tamok Rosta sessions using pure Darwin
  /// syscalls and bounded local session metadata reads so background tabs display real titles before being clicked.
  @concurrent static func batchRostaBackground(
    targets: [SocketProbeTarget],
    rosta: RostaInstallation,
    home: URL,
    environment: [String: String]
  ) async -> [UUID: BackgroundProbe] {
    var found: [UUID: BackgroundProbe] = [:]
    for target in targets {
      guard let root = rostaRoot(socketPath: rosta.socketPath(for: target.name), expectedIdentity: target.socket)
      else { continue }
      let job = root.foreground() ?? root
      let mark = job.agent ?? root.agent
      let title = await LocalConversationTitle.metadata(for: job, home: home, environment: environment)
        .flatMap(LocalConversationTitle.clean)
      if mark != nil || title != nil {
        found[target.id] = BackgroundProbe(agent: mark, title: title)
      }
    }
    return found
  }

  /// Probes live foreground agents for unmounted Tamok Rosta sessions using pure Darwin syscalls.
  @concurrent static func batchRostaAgents(
    targets: [SocketProbeTarget],
    rosta: RostaInstallation
  ) async -> [UUID: AgentIdentity.Mark] {
    var found: [UUID: AgentIdentity.Mark] = [:]
    for target in targets {
      guard let root = rostaRoot(socketPath: rosta.socketPath(for: target.name), expectedIdentity: target.socket),
            let mark = root.foreground()?.agent ?? root.agent else { continue }
      found[target.id] = mark
    }
    return found
  }

  /// Probes live foreground agents and conversation titles for unmounted zmx sessions with one `zmx ls` per directory.
  @concurrent static func batchZmxBackground(
    targets: [SocketProbeTarget],
    backend: ZmxInstallation,
    home: URL,
    environment: [String: String]
  ) async -> [UUID: BackgroundProbe] {
    guard !targets.isEmpty else { return [:] }
    var env = environment
    env["ZMX_DIR"] = backend.directory.path
    guard let bytes = LocalCommand.read(backend.executable, ["ls"], environment: env),
          let output = String(data: bytes, encoding: .utf8) else { return [:] }
    let pids = listedChildren(from: output)
    var found: [UUID: BackgroundProbe] = [:]
    for target in targets {
      let socketPath = backend.directory.appending(path: target.name).path
      guard SocketIdentity(socketPath) == target.socket,
            let pid = pids[target.name],
            let info = resolveOwnedRootInfo(pid),
            let root = Self(info) else { continue }
      let job = root.foreground() ?? root
      let mark = job.agent ?? root.agent
      let title = await LocalConversationTitle.metadata(for: job, home: home, environment: environment)
        .flatMap(LocalConversationTitle.clean)
      if mark != nil || title != nil {
        found[target.id] = BackgroundProbe(agent: mark, title: title)
      }
    }
    return found
  }

  /// Probes live foreground agents for unmounted zmx sessions with a single `zmx ls` per installation directory.
  @concurrent static func batchZmxAgents(
    targets: [SocketProbeTarget],
    backend: ZmxInstallation,
    environment: [String: String]
  ) async -> [UUID: AgentIdentity.Mark] {
    guard !targets.isEmpty else { return [:] }
    var env = environment
    env["ZMX_DIR"] = backend.directory.path
    guard let bytes = LocalCommand.read(backend.executable, ["ls"], environment: env),
          let output = String(data: bytes, encoding: .utf8) else { return [:] }
    let pids = listedChildren(from: output)
    var found: [UUID: AgentIdentity.Mark] = [:]
    for target in targets {
      let socketPath = backend.directory.appending(path: target.name).path
      guard SocketIdentity(socketPath) == target.socket,
            let pid = pids[target.name],
            let info = resolveOwnedRootInfo(pid),
            let root = Self(info),
            let mark = root.foreground()?.agent ?? root.agent else { continue }
      found[target.id] = mark
    }
    return found
  }
}
