#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation

/// All pathname components are pinned for inspection. Only root or the host UID may control an ancestor
/// (including a root-owned sticky temp directory); the discovery root and session directories must be 0700.
struct KeeperDirectory {
  let path: String
  let extraPaths: [String]
  private let flags = O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC

  init(path: String, extraPaths: [String] = []) {
    self.path = path
    self.extraPaths = extraPaths.filter { $0 != path }
  }

  private var allPaths: [String] {
    [path] + extraPaths
  }

  static func peerToken(_ handle: FileHandle) -> Data? {
    UnixSocket.peerToken(handle)
  }

  /// The process that holds the keeper's listening socket: the keeper itself.
  static func peerPID(_ handle: FileHandle) -> pid_t? {
    guard let creds = PlatformSocket.peerCredentials(handle.fileDescriptor), creds.pid > 0 else { return nil }
    return creds.pid
  }

  var isAvailable: Bool {
    for candidate in allPaths {
      if let fd = openRoot(at: candidate) {
        close(fd)
        return true
      }
    }
    return false
  }

  static let defaultMaxEndpoints = 256
  static let maxDirectoryEntries = 1024

  struct ScanResult: Equatable {
    let endpoints: [String: Endpoint]
    let complete: Bool
  }

  func endpoints() -> [String: Endpoint] {
    scanBounded()?.endpoints ?? [:]
  }

  func scan(reservingEntries: Int = 0, maxEndpoints: Int = defaultMaxEndpoints) -> [String: Endpoint]? {
    guard let result = scanBounded(reservingEntries: reservingEntries, maxEndpoints: maxEndpoints),
          result.complete
    else { return nil }
    return result.endpoints
  }

  func scanBounded(reservingEntries: Int = 0, maxEndpoints: Int = defaultMaxEndpoints) -> ScanResult? {
    var found: [String: Endpoint] = [:]
    var openedAny = false
    var complete = true
    let entryBudget = max(0, Self.maxDirectoryEntries - reservingEntries)
    for rootPath in allPaths {
      guard let fd = openRoot(at: rootPath) else { continue }
      openedAny = true
      guard let directory = fdopendir(fd) else { close(fd); return nil }
      defer { closedir(directory) }
      var scannedRoot = false
      for _ in 0 ..< entryBudget {
        errno = 0
        guard let entry = readdir(directory) else {
          guard errno == 0 else { return nil }
          scannedRoot = true
          break
        }
        guard let name = PlatformDirent.name(entry), name.utf8.count <= 48,
              !name.contains(".."),
              name.wholeMatch(of: /[a-zA-Z0-9][a-zA-Z0-9._-]{0,47}/) != nil,
              found[name] == nil else { continue }
        if let endpoint = endpoint(name, root: fd, rootPath: rootPath) {
          if found.count < maxEndpoints {
            found[name] = endpoint
          } else {
            complete = false
          }
        }
      }
      if !scannedRoot {
        complete = false
      }
    }
    return openedAny ? ScanResult(endpoints: found, complete: complete) : nil
  }

  /// The resume command the program running in `name` reported (OSC 7577), which the keeper checked against that
  /// process. Nil once the process has ended.
  func liveResume(_ name: String) -> KeeperResumeRecord? {
    for rootPath in allPaths {
      guard let root = openRoot(at: rootPath) else { continue }
      defer { close(root) }
      let pane = openat(root, name, flags)
      guard pane >= 0 else { continue }
      defer { close(pane) }
      guard isPrivateDirectory(pane), let record = KeeperResumeRecord.read(in: pane) else { continue }
      return record.ownerIsGone ? nil : record
    }
    return nil
  }

  func openRoot() -> Int32? {
    openRoot(at: path)
  }

  func openRoot(at candidate: String) -> Int32? {
    guard candidate.utf8.count < 1024 else { return nil }
    let parts = candidate.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
    guard candidate.first == "/", !parts.isEmpty,
          parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.utf8.contains(0) })
    else { return nil }
    var fd = open("/", flags)
    for part in parts {
      guard fd >= 0 else { return nil }
      let next = openat(fd, String(part), flags)
      close(fd)
      fd = next
      var info = stat()
      guard fd >= 0 else { return nil }
      guard fstat(fd, &info) == 0, info.st_uid == geteuid() || info.st_uid == 0,
            info.st_mode & 0o022 == 0 || (info.st_uid == 0 && info.st_mode & S_ISVTX != 0)
      else { close(fd); return nil }
    }
    guard isPrivateDirectory(fd) else { close(fd); return nil }
    return fd
  }

  private func isPrivateDirectory(_ fd: Int32) -> Bool {
    var info = stat()
    return fstat(fd, &info) == 0 && info.st_uid == geteuid() && info.st_mode & 0o777 == 0o700
  }

  private func endpoint(_ name: String, root: Int32, rootPath: String) -> Endpoint? {
    let fd = openat(root, name, flags)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var info = stat()
    var parent = stat()
    guard isPrivateDirectory(fd), fstat(fd, &parent) == 0, fstatat(fd, "keeper.v1", &info, AT_SYMLINK_NOFOLLOW) == 0,
          info.st_uid == geteuid(), info.st_mode & (S_IFMT | 0o777) == (S_IFSOCK | 0o600)
    else { return nil }
    var alias = stat()
    let history = fstatat(fd, "history.v1", &alias, AT_SYMLINK_NOFOLLOW) == 0 &&
      alias.st_dev == info.st_dev && alias.st_ino == info.st_ino
    return Endpoint(
      path: rootPath + "/" + name + "/keeper.v1",
      device: info.st_dev,
      inode: info.st_ino,
      directoryDevice: parent.st_dev,
      directoryInode: parent.st_ino, hasHistory: history
    )
  }

  func contains(_ endpoint: Endpoint, name: String) -> Bool {
    for rootPath in allPaths {
      guard endpoint.path == rootPath + "/" + name + "/keeper.v1",
            let root = openRoot(at: rootPath) else { continue }
      defer { close(root) }
      return self.endpoint(name, root: root, rootPath: rootPath) == endpoint
    }
    return false
  }

  /// Revalidate the endpoint after connecting and before sending the request. The socket itself authenticates the peer.
  func connect(_ endpoint: Endpoint, name: String, request: Request) -> FileHandle? {
    guard contains(endpoint, name: name) else { return nil }
    let fd = socket(AF_UNIX, PlatformSocket.stream, 0)
    guard fd >= 0 else { return nil }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
          PlatformSocket.disableSigpipe(fd)
    else { return nil }
    let connected = PlatformSocket.connectUnix(fd, path: endpoint.path)
    guard connected == 0, PlatformSocket.peerCredentials(fd)?.uid == geteuid(),
          contains(endpoint, name: name),
          let bytesToSend = request.header(for: handle, endpoint: endpoint),
          send(fd, bytesToSend, bytesToSend.count, PlatformSocket.sendNoSignalFlags) == bytesToSend.count
    else { return nil }
    return handle
  }
}

extension KeeperDirectory {
  /// `keyboardNotify` also offers change notices: a J 0 1 grant and an S 0 1 change watch.
  enum WatchMode: UInt8 { case preview, managed, size, keyboard, keyboardNotify }

  enum Request {
    case localAttach(columns: UInt8, rows: UInt8, peer: Data)
    case progressiveAttach(columns: UInt8, rows: UInt8, peer: Data?)
    case history(offset: UInt64, peer: Data)
    case status, extendedWatch(WatchMode), sizeClaim(peer: Data), keyboardClaim(peer: Data, notify: Bool), screen
    case prompt(peer: Data)
    case changeWatch, claim(length: Int, peer: Data)
    case rawInput(length: Int, peer: Data)
    case displayPrint(length: Int, peer: Data)
    case detachController(peer: Data)

    /// The preview watch the host has always sent (`W 1 0`); `status` (`W 0 0`) is one row without capabilities.
    static var watch: Self {
      .extendedWatch(.preview)
    }

    private var fixedHeader: [UInt8]? {
      switch self {
      case let .extendedWatch(mode): [1, 0x57, 1, mode.rawValue]
      case .status: [1, 0x57, 0, 0]
      case .screen: [1, 0x53, 0, 0]
      case .changeWatch: [1, 0x53, 0, 1]
      default: nil
      }
    }

    func header(for handle: FileHandle, endpoint: Endpoint) -> [UInt8]? {
      if let fixedHeader {
        return fixedHeader
      }
      return verifiedRequestHeader(for: handle, endpoint: endpoint)
    }

    private func verifiedRequestHeader(for handle: FileHandle, endpoint: Endpoint) -> [UInt8]? {
      switch self {
      case let .localAttach(columns, rows, peer):
        endpoint.verifiedHeader([1, 0x4C, columns, rows], on: handle, peer: peer)
      case let .progressiveAttach(columns, rows, peer):
        endpoint.progressiveHeader(columns: columns, rows: rows, on: handle, peer: peer)
      case let .keyboardClaim(peer, notify):
        endpoint.verifiedHeader([1, 0x4A, 0, notify ? 1 : 0], on: handle, peer: peer)
      case let .sizeClaim(peer):
        endpoint.verifiedHeader([1, 0x5A, 0, 0], on: handle, peer: peer)
      case let .history(offset, peer):
        endpoint.verifiedHeader(withUnsafeBytes(of: offset.bigEndian) { [1, 0x48, 0, 0] + $0 }, on: handle, peer: peer)
      case let .prompt(peer):
        endpoint.verifiedHeader([1, 0x50, 0, 0], on: handle, peer: peer)
      case .claim, .rawInput, .displayPrint, .detachController:
        localActionHeader(for: handle, endpoint: endpoint)
      case .extendedWatch, .status, .screen, .changeWatch:
        nil
      }
    }

    private func localActionHeader(for handle: FileHandle, endpoint: Endpoint) -> [UInt8]? {
      switch self {
      case let .claim(length, peer):
        endpoint.claimHeader(length: length, on: handle, peer: peer)
      case let .rawInput(length, peer):
        endpoint.rawPayloadHeader(opcode: 0x52, length: length, on: handle, peer: peer)
      case let .displayPrint(length, peer):
        endpoint.rawPayloadHeader(opcode: 0x4D, length: length, on: handle, peer: peer)
      case let .detachController(peer):
        endpoint.verifiedHeader([1, 0x58, 0, 0], on: handle, peer: peer)
      default:
        nil
      }
    }
  }

  struct Endpoint: Equatable {
    let path: String
    let device: dev_t
    let inode: ino_t
    let directoryDevice: dev_t
    let directoryInode: ino_t
    var hasHistory = false

    func claimHeader(length: Int, on handle: FileHandle, peer: Data) -> [UInt8]? {
      guard (1 ... 1023).contains(length) else { return nil }
      return verifiedHeader([1, 0x43, UInt8(length >> 8), UInt8(truncatingIfNeeded: length)], on: handle, peer: peer)
    }

    func rawPayloadHeader(opcode: UInt8, length: Int, on handle: FileHandle, peer: Data) -> [UInt8]? {
      guard (1 ... 8192).contains(length) else { return nil }
      return verifiedHeader(
        [1, opcode, UInt8(length >> 8), UInt8(truncatingIfNeeded: length)],
        on: handle,
        peer: peer
      )
    }

    func progressiveHeader(columns: UInt8, rows: UInt8, on handle: FileHandle, peer: Data?) -> [UInt8]? {
      let header: [UInt8] = [1, 0x46, columns, rows]
      if columns == 0, rows == 0 {
        return peer.map { verifiedHeader(header, on: handle, peer: $0) } ?? header
      }
      guard columns > 0, rows > 0, let peer else { return nil }
      return verifiedHeader(header, on: handle, peer: peer)
    }

    func verifiedHeader(_ bytes: [UInt8], on handle: FileHandle, peer: Data) -> [UInt8]? {
      guard KeeperDirectory.peerToken(handle) == peer, ownsPeerDirectory(handle) else { return nil }
      return bytes
    }

    /// A moved or hard-linked socket can lead to a keeper launched in a sibling directory.
    func ownsPeerDirectory(_ handle: FileHandle) -> Bool {
      guard let pid = KeeperDirectory.peerPID(handle) else { return false }
      #if os(macOS)
        var info = proc_vnodepathinfo()
        let count = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, count) == count else { return false }
        let cwd = info.pvi_cdir.vip_vi.vi_stat
        return cwd.vst_dev == UInt32(bitPattern: directoryDevice) && cwd.vst_ino == directoryInode
      #elseif os(Linux)
        var cwd = stat()
        guard stat("/proc/\(pid)/cwd", &cwd) == 0 else { return false }
        return cwd.st_dev == directoryDevice && cwd.st_ino == directoryInode
      #else
        return false
      #endif
    }
  }
}
