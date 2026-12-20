import Darwin
import Foundation
import TamokClient
import TamokProtocol

extension LocalShell {
  var isExternalRosta: Bool {
    rostaSession != nil
  }

  init(
    id: UUID = UUID(),
    folder: String,
    agent: StartAgent? = nil,
    customTitle: String? = nil,
    socket: SocketIdentity,
    externalRostaSession: String,
    rostaDirectory: String? = nil
  ) {
    self.init(
      id: id, folder: folder, socket: socket, agent: agent, customTitle: customTitle,
      backend: .rosta, rostaSession: externalRostaSession, rostaDirectory: rostaDirectory
    )
  }
}

extension WorkspaceLayout {
  /// Appends a tab to the first split without changing the selected tab when another tab is already open.
  /// Returns true only when the split was previously empty (making the new tab immediately visible).
  @discardableResult
  mutating func appendUnfocused(_ key: HostSessionKey) -> Bool {
    guard !panes.contains(where: { $0.key == key }) else { return false }
    let wasEmpty = splits[0].tabs.isEmpty
    splits[0].tabs.append(Pane(key: key))
    if wasEmpty {
      splits[0].index = 0
    }
    return wasEmpty
  }
}

extension Workspace {
  /// Surfaces externally discovered Rosta sessions as unfocused tabs in their matching worktree tab bar
  /// without stealing focus or auto-attaching until the user clicks the tab.
  func registerExternalRostaTabs(_ discovered: [LocalShell]) {
    guard !discovered.isEmpty else { return }
    var changed = false
    for shell in discovered {
      let key = Self.key(for: shell.id)
      var folderLayout = contexts.folders[shell.folder] ?? .emptyFolder
      guard !folderLayout.panes.contains(where: { $0.key == key }) else { continue }
      let becameVisible = folderLayout.appendUnfocused(key)
      contexts.folders[shell.folder] = folderLayout
      changed = true
      if becameVisible, contexts.path == shell.folder {
        local?.waitingForResume.insert(shell.id)
      }
    }
    if changed, started {
      saveLayout()
    }
  }
}

/// Read-only discovery of Rosta sessions started outside Workspace (e.g. `rosta new`).
nonisolated enum LocalRostaExternalDiscovery {
  struct ExternalSession: Equatable, Sendable {
    let name: String
    let socket: SocketIdentity
    let cwd: String
    let title: String?
    let agent: StartAgent?
  }

  struct Scan: Sendable {
    var sessions: [ExternalSession] = []
    /// Session folders whose keeper has not bound `keeper.v1` yet. A dead session's stale socket is not one.
    var awaitingKeeper: Set<String> = []
  }

  private struct SessionMetaRecord: Decodable {
    let cwd: String?
    let command: String?
  }

  static func isValidSessionName(_ name: String) -> Bool {
    guard !name.isEmpty, name.utf8.count <= 48, name != ".", name != "..",
          !name.contains(".."), !name.contains("/")
    else { return false }
    return name.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]{0,47}/) != nil
  }

  /// Scans `sessionsDirectory` off the main actor for live, user-owned Rosta sessions not yet in `knownNames`.
  /// Strictly read-only: never attaches or sends bytes to any session.
  @concurrent static func discover(
    in sessionsDirectory: URL,
    knownNames: Set<String>
  ) async -> Scan {
    let rootFD = open(sessionsDirectory.path, O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard rootFD >= 0 else { return Scan() }
    var rootInfo = stat()
    guard fstat(rootFD, &rootInfo) == 0,
          rootInfo.st_uid == getuid(),
          (rootInfo.st_mode & 0o777) == 0o700,
          let dir = fdopendir(rootFD)
    else {
      close(rootFD)
      return Scan()
    }
    defer { closedir(dir) }
    var scan = Scan()
    var inspected = 0
    while inspected < 128, scan.sessions.count < 64, let entry = readdir(dir) {
      inspected += 1
      let name = withUnsafeBytes(of: entry.pointee.d_name) {
        String(bytes: $0.prefix(Int(entry.pointee.d_namlen)), encoding: .utf8)
      }
      guard let name, isValidSessionName(name), !knownNames.contains(name) else { continue }
      if let found = inspect(name: name, rootFD: rootFD, sessionsDirectory: sessionsDirectory) {
        scan.sessions.append(found)
      } else if awaitsKeeper(name: name, rootFD: rootFD) {
        scan.awaitingKeeper.insert(name)
      }
    }
    scan.sessions.sort { $0.name < $1.name }
    return scan
  }

  private static func awaitsKeeper(name: String, rootFD: Int32) -> Bool {
    var info = stat()
    return fstatat(rootFD, name + "/keeper.v1", &info, AT_SYMLINK_NOFOLLOW) != 0 && errno == ENOENT
  }

  private static func inspect(name: String, rootFD: Int32, sessionsDirectory: URL) -> ExternalSession? {
    let dirFD = openat(rootFD, name, O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard dirFD >= 0 else { return nil }
    defer { close(dirFD) }
    var dirStat = stat()
    var sockStat = stat()
    guard fstat(dirFD, &dirStat) == 0, dirStat.st_uid == getuid(), (dirStat.st_mode & 0o777) == 0o700,
          fstatat(dirFD, "keeper.v1", &sockStat, AT_SYMLINK_NOFOLLOW) == 0,
          sockStat.st_uid == getuid(),
          (sockStat.st_mode & (S_IFMT | 0o777)) == (S_IFSOCK | 0o600)
    else { return nil }
    let socketPath = sessionsDirectory.appending(path: name, directoryHint: .isDirectory)
      .appending(path: "keeper.v1").path
    guard let identity = SocketIdentity(socketPath),
          let keeperPID = probeLiveKeeperPID(socket: socketPath)
    else { return nil }
    let meta = readPrivateJSON(SessionMetaRecord.self, dirFD: dirFD, file: "meta.json")
    let ownsDir = keeperOwnsDirectory(keeperPID, device: dirStat.st_dev, inode: dirStat.st_ino)
    guard let rawCwd = (ownsDir ? liveChildCwd(keeperPID: keeperPID) : nil) ?? meta?.cwd,
          rawCwd.hasPrefix("/")
    else { return nil }
    let canonicalCwd = LocalRepositories.resolvedPath(rawCwd)
    let labels = readPrivateJSON([String: String].self, dirFD: dirFD, file: "labels.json") ?? [:]
    let title = LocalShell.tabName(labels["title"] ?? name) ?? name
    let agent = inferAgent(command: meta?.command, keeperPID: ownsDir ? keeperPID : nil)
    return ExternalSession(name: name, socket: identity, cwd: canonicalCwd, title: title, agent: agent)
  }

  private static func keeperOwnsDirectory(_ pid: pid_t, device: dev_t, inode: ino_t) -> Bool {
    var info = proc_vnodepathinfo()
    let size = Int32(MemoryLayout.size(ofValue: info))
    guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return false }
    let stat = info.pvi_cdir.vip_vi.vi_stat
    return stat.vst_dev == UInt32(bitPattern: device) && stat.vst_ino == inode
  }

  private static func probeLiveKeeperPID(socket path: String) -> pid_t? {
    var address = sockaddr_un()
    let bytes = path.utf8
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
    var uid: uid_t = 0
    var gid: gid_t = 0
    var pid: pid_t = 0
    var size = socklen_t(MemoryLayout.size(ofValue: pid))
    guard connected == 0,
          getpeereid(fd, &uid, &gid) == 0, uid == getuid(),
          getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0, pid > 0
    else { return nil }
    return pid
  }

  private static func liveChildCwd(keeperPID: pid_t) -> String? {
    var children = [pid_t](repeating: 0, count: 16)
    let count = Int(proc_listchildpids(keeperPID, &children, Int32(children.count * MemoryLayout<pid_t>.stride)))
    guard count > 0 else { return nil }
    for child in children.prefix(min(count, children.count)) where child > 0 {
      var info = proc_vnodepathinfo()
      let size = Int32(MemoryLayout.size(ofValue: info))
      guard proc_pidinfo(child, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { continue }
      let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) {
        String(bytes: $0.prefix { $0 != 0 }, encoding: .utf8)
      }
      if let path, path.hasPrefix("/") {
        return path
      }
    }
    return nil
  }

  private static func inferAgent(command: String?, keeperPID: pid_t?) -> StartAgent? {
    if let command, let matched = agentFromProgramName(command) {
      return matched
    }
    guard let keeperPID else { return nil }
    var children = [pid_t](repeating: 0, count: 16)
    let count = Int(proc_listchildpids(keeperPID, &children, Int32(children.count * MemoryLayout<pid_t>.stride)))
    guard count > 0 else { return nil }
    for child in children.prefix(min(count, children.count)) where child > 0 {
      guard let exe = executablePath(child),
            let matched = agentFromProgramName(URL(filePath: exe).lastPathComponent)
      else { continue }
      return matched
    }
    return nil
  }

  /// The child's executable. An agent CLI that updated itself in place can leave `proc_pidpath` failing with ENOENT
  /// for processes started before the update; the path the process was started from is then read from its arguments.
  static func executablePath(_ pid: pid_t, pidPath: (pid_t) -> String? = pidPath) -> String? {
    pidPath(pid) ?? startedPath(pid)
  }

  private static func pidPath(_ pid: pid_t) -> String? {
    var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    guard proc_pidpath(pid, &path, UInt32(path.count)) > 0, let end = path.firstIndex(of: 0) else { return nil }
    return String(bytes: path[..<end].map(UInt8.init(bitPattern:)), encoding: .utf8)
  }

  /// `KERN_PROCARGS2` holds argc, then the path given to `execve`, NUL-terminated. The kernel needs a buffer of
  /// `KERN_ARGMAX` bytes; a size query without one fails.
  private static func startedPath(_ pid: pid_t) -> String? {
    var argmax: Int32 = 0
    var length = MemoryLayout<Int32>.size
    var limit: [Int32] = [CTL_KERN, KERN_ARGMAX]
    guard sysctl(&limit, 2, &argmax, &length, nil, 0) == 0, argmax > 0, argmax <= 4 << 20 else { return nil }
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = Int(argmax)
    var buffer = [UInt8](repeating: 0, count: size)
    let start = MemoryLayout<Int32>.size
    guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > start else { return nil }
    let end = buffer[start ..< size].prefix(Int(MAXPATHLEN)).firstIndex(of: 0) ?? start
    guard end > start else { return nil }
    return String(bytes: buffer[start ..< end], encoding: .utf8)
  }

  private static func agentFromProgramName(_ name: String) -> StartAgent? {
    switch name.lowercased() {
    case "claude": .claude
    case "codex": .codex
    case "opencode": .opencode
    case "pi": .pi
    default: nil
    }
  }

  private static func readPrivateJSON<T: Decodable>(_ type: T.Type, dirFD: Int32, file: String) -> T? {
    let fd = openat(dirFD, file, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid() else { return nil }
    var data = Data()
    var buf = [UInt8](repeating: 0, count: 4096)
    while data.count <= 16384 {
      let n = read(fd, &buf, buf.count)
      if n > 0 {
        guard data.count + n <= 16384 else { return nil }
        data.append(buf, count: n)
      } else if n == 0 {
        return try? JSONDecoder().decode(type, from: data)
      } else if errno == EINTR {
        continue
      } else {
        return nil
      }
    }
    return nil
  }

  /// Matches `cwd` to the most specific known repository or worktree folder (exact match or deepest prefix).
  static func matchingFolder(for cwd: String, among worktreePaths: [String]) -> String? {
    let canonicalCwd = LocalRepositories.resolvedPath(cwd)
    var bestMatch: (original: String, canonicalLength: Int)?
    for original in worktreePaths {
      let canonical = LocalRepositories.resolvedPath(original)
      guard canonicalCwd == canonical || canonicalCwd.hasPrefix(canonical + "/") else { continue }
      if let existing = bestMatch, existing.canonicalLength >= canonical.count {
        continue
      }
      bestMatch = (original, canonical.count)
    }
    return bestMatch?.original
  }
}

extension LocalWorkspace {
  /// Discovers live Rosta sessions created outside Workspace, in its own session folder and the companion one, whose
  /// cwd belongs to a tracked repo/worktree, and surfaces them as attachable `.rosta` tabs without duplicating
  /// existing tabs or stealing keyboard focus. Session folders whose keeper has not bound its socket yet stay watched
  /// until it does.
  func syncExternalRostaSessions(expectedRevision: Int) async {
    guard let rosta else { return }
    let tabbed = rostaSessionNames(of: rosta)
    var found: [(folder: URL, session: LocalRostaExternalDiscovery.ExternalSession)] = []
    var starting: [String] = []
    for folder in rosta.watchedDirectories {
      let scan = await LocalRostaExternalDiscovery.discover(in: folder, knownNames: tabbed[folder.path] ?? [])
      found += scan.sessions.map { (folder, $0) }
      starting += scan.awaitingKeeper.map { folder.appending(path: $0, directoryHint: .isDirectory).path }
    }
    guard revision == expectedRevision else { return }
    rostaState.watch?.follow(sessionFolders: Array(starting.sorted().prefix(LocalRostaFolderWatch.sessionFolderLimit)))
    let worktreePaths = trackedWorktreePaths()
    guard !found.isEmpty, !worktreePaths.isEmpty else { return }
    let current = rostaSessionNames(of: rosta)
    var addedShells: [LocalShell] = []
    for (folder, session) in found where current[folder.path]?.contains(session.name) != true {
      guard let matchedFolder = LocalRostaExternalDiscovery.matchingFolder(for: session.cwd, among: worktreePaths)
      else { continue }
      addedShells.append(LocalShell(
        folder: matchedFolder, agent: session.agent, customTitle: session.title, socket: session.socket,
        externalRostaSession: session.name, rostaDirectory: folder.path
      ))
    }
    guard !addedShells.isEmpty else { return }
    addImported(addedShells)
    onExternalRostaDiscovered?(addedShells)
  }

  /// The rosta sessions Workspace already has a tab for, by session folder path.
  private func rostaSessionNames(of rosta: RostaInstallation) -> [String: Set<String>] {
    sessions.filter { $0.effectiveBackend == .rosta }
      .reduce(into: [:]) { names, shell in names[rosta.directoryPath(of: shell), default: []].insert(shell.name) }
  }

  private func trackedWorktreePaths() -> [String] {
    var paths = repos.flatMap { ($0.worktrees ?? []).map(\.path) }
    paths.append(contentsOf: added)
    if !folder.isEmpty {
      paths.append(folder)
    }
    return paths
  }
}
