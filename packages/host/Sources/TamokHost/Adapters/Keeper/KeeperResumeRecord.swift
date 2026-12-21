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

/// A rule is an operator-authored argv template. The only substitution is one complete UUID argument.
struct KeeperResumeRule: Codable, Equatable, Sendable {
  var executable: String?
  var arguments: [String]?
  var folder: String?

  func allows(
    _ record: KeeperResumeRecord,
    locate: (StartAgent) -> String? = StartModelCatalog.findExecutable
  ) -> Bool {
    if let folder, !folder.utf8.elementsEqual(record.cwd.utf8) {
      return false
    }
    if let executable, let arguments {
      guard record.matchesExecutable(executable), arguments.count == record.argv.count - 1 else { return false }
      return zip(arguments, record.argv.dropFirst()).allSatisfy { pattern, argument in
        pattern == "{uuid}" ? Self.uuid(argument) != nil : pattern.utf8.elementsEqual(argument.utf8)
      }
    }
    // A folder-only grant covers the installed agents' fixed UUID resume forms.
    // An arbitrary executable or extra agent options still require their own template or a tap.
    guard executable == nil, arguments == nil, folder != nil, record.argv.count == 3,
          let id = Self.uuid(record.argv[2]) else { return false }
    return [StartAgent.claude, .codex].contains { agent in
      guard let path = locate(agent), record.matchesExecutable(path),
            let expected = KeeperHookResume.arguments(agent: agent, executable: path, session: id) else { return false }
      return record.argv[1] == expected[1]
    }
  }

  private static func uuid(_ argument: String) -> UUID? {
    guard argument.utf8.count == 36 else { return nil }
    return UUID(uuidString: argument)
  }
}

struct KeeperResumeRecord {
  let digest: String
  let pid: Int32
  let birth: UInt64
  let date: Date
  let executable: String
  let cwd: String
  let home: String
  let argv: [String]
  let folderDevice: dev_t
  let folderInode: ino_t
  let binaryDevice: dev_t
  let binaryInode: ino_t
  let socketDevice: dev_t
  let socketInode: ino_t

  init?(_ bytes: Data) {
    guard bytes.count <= 16384, bytes.last == 0 else { return nil }
    let parts = bytes.dropLast().split(separator: 0, omittingEmptySubsequences: false)
    let fields = parts.compactMap { String(bytes: $0, encoding: .utf8) }
    guard fields.count == parts.count, (5 ... 68).contains(fields.count),
          fields[1 ... 3].allSatisfy({ $0.hasPrefix("/") }), !fields[4].isEmpty,
          fields.allSatisfy({ !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) })
    else { return nil }
    let meta = fields[0].split(separator: " ")
    guard meta.count == 11, meta[0] == "1", UInt32(meta[1]) == geteuid(),
          let pid = Int32(meta[2]), pid > 0, let birth = UInt64(meta[3]), let time = Int64(meta[4]),
          let fd = dev_t(meta[5]), let fi = ino_t(meta[6]), let bd = dev_t(meta[7]), let bi = ino_t(meta[8]),
          let sd = dev_t(meta[9]), let si = ino_t(meta[10])
    else { return nil }
    self.pid = pid
    self.birth = birth
    date = Date(timeIntervalSince1970: Double(time))
    executable = fields[1]
    cwd = fields[2]
    home = fields[3]
    argv = Array(fields.dropFirst(4))
    folderDevice = fd
    folderInode = fi
    binaryDevice = bd
    binaryInode = bi
    socketDevice = sd
    socketInode = si
    digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
  }

  /// The record in an opened pane directory.
  static func read(in pane: Int32) -> Self? {
    let fd = openat(pane, "resume.v1", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & (S_IFMT | 0o777) == S_IFREG | 0o600,
          info.st_uid == geteuid(), info.st_size <= 16384,
          let bytes = try? handle.read(upToCount: 16385) else { return nil }
    return Self(bytes)
  }

  func matchesExecutable(_ name: String) -> Bool {
    let url = URL(fileURLWithPath: name)
    guard name.hasPrefix("/"), let canonical = FileAccessPolicy.realPath(name) else { return false }
    return canonical.utf8.elementsEqual(executable.utf8)
      && (argv[0].utf8.elementsEqual(name.utf8) || argv[0].utf8.elementsEqual(url.lastPathComponent.utf8))
  }

  var ownerIsGone: Bool {
    #if os(macOS)
      var info = proc_bsdinfo()
      let size = Int32(MemoryLayout.size(ofValue: info))
      guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else {
        return kill(pid, 0) < 0 && errno == ESRCH
      }
      return birth != info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec || info.pbi_status == SZOMB
    #elseif os(Linux)
      guard let stat = LinuxProcessTable.readStat(pid: pid), let facts = KernelProcess.facts(pid) else {
        return kill(pid, 0) < 0 && errno == ESRCH
      }
      return birth != facts.startSeconds * 1_000_000 + facts.startMicros || stat.isZombie
    #else
      return kill(pid, 0) < 0 && errno == ESRCH
    #endif
  }

  var pathsMatch: Bool {
    var folder = stat(), binary = stat()
    return lstat(cwd, &folder) == 0 && folder.st_mode & S_IFMT == S_IFDIR
      && folder.st_dev == folderDevice && folder.st_ino == folderInode
      && lstat(executable, &binary) == 0 && binary.st_mode & S_IFMT == S_IFREG
      && binary.st_dev == binaryDevice && binary.st_ino == binaryInode
      && binary.st_mode & 0o6022 == 0 && (binary.st_uid == geteuid() || binary.st_uid == 0)
      && access(executable, X_OK) == 0
  }

  /// A visible, unambiguous representation including bidi controls and argument boundaries.
  var preview: String {
    let command = argv.map(\.debugDescriptionASCII).joined(separator: " ")
    return argv[0] == executable ? command : executable.debugDescriptionASCII + " · argv " + command
  }
}

private extension String {
  var debugDescriptionASCII: String {
    "\"" + unicodeScalars.map { scalar -> String in
      switch scalar.value {
      case 34: "\\\""
      case 92: "\\\\"
      case 32 ... 126: String(scalar)
      default: "\\u{" + String(scalar.value, radix: 16) + "}"
      }
    }.joined() + "\""
  }
}
