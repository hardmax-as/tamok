#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol

/// Parsed `/proc/<pid>/stat` fields (TAM-253). Handles process names containing spaces or `)`.
public struct LinuxProcStat: Equatable, Sendable {
  public let pid: Int32
  public let comm: String
  public let state: Character
  public let ppid: Int32
  public let pgrp: Int32
  public let ttyNr: Int32
  public let tpgid: Int32
  public let utimeTicks: UInt64
  public let stimeTicks: UInt64
  public let cutimeTicks: UInt64
  public let cstimeTicks: UInt64
  public let startTicks: UInt64
  public let rssPages: UInt64

  public var isZombie: Bool {
    state == "Z"
  }

  public var isStopped: Bool {
    state == "T" || state == "t"
  }
}

/// One process read from a Linux `/proc/<pid>` tree (compiled on all platforms so macOS CI tests it too).
public struct LinuxProcessEntry: Equatable, Sendable {
  public let stat: LinuxProcStat
  public let uid: UInt32?
  public let cmdline: [String]
  public let cwd: String?
  public let executable: String?
}

/// Bounded, read-only parser for Linux `/proc` trees (TAM-253). Tolerates processes vanishing mid-scan.
public enum LinuxProcessTable {
  public static let maxFileBytes = 64 * 1024
  public static let maxProcessEntries = 16384
  public static let maxPathBytes = 4096

  /// Parses `/proc/<pid>/stat`, locating the last `)` so comm names with spaces or `)` never misalign fields.
  public static func parseStat(_ text: String) -> LinuxProcStat? {
    guard text.utf8.count <= maxFileBytes,
          let openParen = text.firstIndex(of: "("),
          let closeParen = text.lastIndex(of: ")"),
          openParen < closeParen
    else { return nil }
    let pidText = text[..<openParen].trimmingCharacters(in: .whitespacesAndNewlines)
    guard let pid = Int32(pidText), pid > 0 else { return nil }
    let comm = String(text[text.index(after: openParen) ..< closeParen])
    let after = text[text.index(after: closeParen)...]
    let fields = after.split(whereSeparator: \.isWhitespace)
    // Field index after `)`: 0=state(3), 1=ppid(4), 2=pgrp(5), 4=tty_nr(7), 5=tpgid(8),
    // 11=utime(14), 12=stime(15), 13=cutime(16), 14=cstime(17), 19=starttime(22), 21=rss(24).
    guard fields.count > 21,
          let stateChar = fields[0].first,
          let ppid = Int32(fields[1]),
          let pgrp = Int32(fields[2]),
          let ttyNr = Int32(fields[4]),
          let tpgid = Int32(fields[5]),
          let utime = UInt64(fields[11]),
          let stime = UInt64(fields[12]),
          let cutime = Int64(fields[13]),
          let cstime = Int64(fields[14]),
          let start = UInt64(fields[19]),
          let rss = Int64(fields[21])
    else { return nil }
    return LinuxProcStat(
      pid: pid,
      comm: comm,
      state: stateChar,
      ppid: ppid,
      pgrp: pgrp,
      ttyNr: ttyNr,
      tpgid: tpgid,
      utimeTicks: utime,
      stimeTicks: stime,
      cutimeTicks: UInt64(max(0, cutime)),
      cstimeTicks: UInt64(max(0, cstime)),
      startTicks: start,
      rssPages: UInt64(max(0, rss))
    )
  }

  /// Splits NUL-delimited `/proc/<pid>/cmdline` bytes within `maxBytes`.
  public static func parseCmdline(_ data: Data, maxBytes: Int = maxFileBytes) -> [String] {
    let slice = data.prefix(maxBytes)
    guard !slice.isEmpty else { return [] }
    return slice.split(separator: 0, omittingEmptySubsequences: true)
      .compactMap { String(data: $0, encoding: .utf8) }
  }

  /// Extracts the effective UID (second column of `Uid:`) from `/proc/<pid>/status`.
  public static func parseStatusUID(_ text: String) -> UInt32? {
    for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("Uid:") {
      let cols = line.dropFirst(4).split(whereSeparator: \.isWhitespace)
      if cols.count >= 2, let euid = UInt32(cols[1]) {
        return euid
      }
      if let uid = cols.first.flatMap({ UInt32($0) }) {
        return uid
      }
    }
    return nil
  }

  /// Extracts `btime <seconds>` from `/proc/stat`.
  public static func parseBootTime(_ text: String) -> UInt64? {
    for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("btime ") {
      let parts = line.split(whereSeparator: \.isWhitespace)
      if parts.count >= 2, let seconds = UInt64(parts[1]) {
        return seconds
      }
    }
    return nil
  }

  public static func readStat(pid: Int32, procRoot: String = "/proc") -> LinuxProcStat? {
    guard pid > 0, let data = readBoundedFile("\(procRoot)/\(pid)/stat", limit: maxFileBytes),
          let text = String(data: data, encoding: .utf8) else { return nil }
    return parseStat(text)
  }

  public static func readUID(pid: Int32, procRoot: String = "/proc") -> UInt32? {
    guard pid > 0, let data = readBoundedFile("\(procRoot)/\(pid)/status", limit: maxFileBytes),
          let text = String(data: data, encoding: .utf8) else { return nil }
    return parseStatusUID(text)
  }

  public static func readCmdline(pid: Int32, procRoot: String = "/proc") -> [String] {
    guard pid > 0, let data = readBoundedFile("\(procRoot)/\(pid)/cmdline", limit: maxFileBytes) else { return [] }
    return parseCmdline(data)
  }

  public static func readCwd(pid: Int32, procRoot: String = "/proc") -> String? {
    guard pid > 0 else { return nil }
    return readLink("\(procRoot)/\(pid)/cwd")
  }

  public static func readExecutable(pid: Int32, procRoot: String = "/proc") -> String? {
    guard pid > 0 else { return nil }
    return readLink("\(procRoot)/\(pid)/exe")
  }

  public static func readEntry(pid: Int32, procRoot: String = "/proc") -> LinuxProcessEntry? {
    guard let stat = readStat(pid: pid, procRoot: procRoot) else { return nil }
    return LinuxProcessEntry(
      stat: stat,
      uid: readUID(pid: pid, procRoot: procRoot),
      cmdline: readCmdline(pid: pid, procRoot: procRoot),
      cwd: readCwd(pid: pid, procRoot: procRoot),
      executable: readExecutable(pid: pid, procRoot: procRoot)
    )
  }

  /// Scans all numeric PID directories under `procRoot`, skipping vanished or unreadable entries.
  public static func scanStats(procRoot: String = "/proc") -> [Int32: LinuxProcStat] {
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: procRoot) else { return [:] }
    var result: [Int32: LinuxProcStat] = [:]
    var visited = 0
    for name in names {
      guard visited < maxProcessEntries else { break }
      guard let pid = Int32(name), pid > 0 else { continue }
      visited += 1
      if let stat = readStat(pid: pid, procRoot: procRoot) {
        result[pid] = stat
      }
    }
    return result
  }

  public static func bootTimeSeconds(procRoot: String = "/proc") -> UInt64 {
    guard let data = readBoundedFile("\(procRoot)/stat", limit: maxFileBytes),
          let text = String(data: data, encoding: .utf8),
          let seconds = parseBootTime(text)
    else { return 0 }
    return seconds
  }

  public static func bootID(procRoot: String = "/proc") -> String? {
    guard let data = readBoundedFile("\(procRoot)/sys/kernel/random/boot_id", limit: 128),
          let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
          !text.isEmpty
    else { return nil }
    return text
  }

  /// Checks whether `pid` owns an established loopback TCP socket matching `port` ↔ `clientPort` via `/proc`.
  public static func ownsLoopbackTCPSocket(
    pid: Int32, port: Int, clientPort: Int, ipv6: Bool, procRoot: String = "/proc"
  ) -> Bool {
    guard pid > 0, (1 ... 65535).contains(port), (1 ... 65535).contains(clientPort) else { return false }
    let inodes = socketInodes(pid: pid, procRoot: procRoot)
    guard !inodes.isEmpty else { return false }
    let netPath = "\(procRoot)/net/\(ipv6 ? "tcp6" : "tcp")"
    guard let data = readBoundedFile(netPath, limit: 512 * 1024),
          let text = String(data: data, encoding: .utf8)
    else { return false }
    let targetLocal = String(format: "%04X", port)
    let targetRemote = String(format: "%04X", clientPort)
    let loopbackHex = ipv6 ? "00000000000000000000000001000000" : "0100007F"
    for line in text.split(whereSeparator: \.isNewline).dropFirst() {
      let cols = line.split(whereSeparator: \.isWhitespace)
      guard cols.count >= 10, cols[3] == "01", inodes.contains(String(cols[9])) else { continue }
      let local = cols[1].split(separator: ":")
      let remote = cols[2].split(separator: ":")
      guard local.count == 2, remote.count == 2 else { continue }
      if local[0].uppercased() == loopbackHex, remote[0].uppercased() == loopbackHex,
         local[1].uppercased() == targetLocal, remote[1].uppercased() == targetRemote
      {
        return true
      }
    }
    return false
  }

  /// Returns IPv4 loopback TCP listening ports owned by `pid` from `/proc/<pid>/fd` + `/proc/net/tcp`.
  public static func listeningLoopbackIPv4Ports(pid: Int32, procRoot: String = "/proc") -> Set<UInt16> {
    let inodes = socketInodes(pid: pid, procRoot: procRoot)
    guard !inodes.isEmpty,
          let data = readBoundedFile("\(procRoot)/net/tcp", limit: 2 * 1024 * 1024),
          let text = String(bytes: data, encoding: .utf8)
    else { return [] }
    var ports: Set<UInt16> = []
    for line in text.split(whereSeparator: \.isNewline).dropFirst() {
      let cols = line.split(whereSeparator: \.isWhitespace)
      guard cols.count >= 10, cols[3] == "0A", inodes.contains(String(cols[9])),
            cols[1].hasPrefix("0100007F:")
      else { continue }
      let hexPort = cols[1].dropFirst("0100007F:".count)
      if let port = UInt16(hexPort, radix: 16), port > 0 {
        ports.insert(port)
      }
    }
    return ports
  }

  fileprivate static func socketInodes(pid: Int32, procRoot: String, limit: Int = 4096) -> Set<String> {
    let fdDir = "\(procRoot)/\(pid)/fd"
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: fdDir) else { return [] }
    var inodes: Set<String> = []
    for name in names.prefix(limit) {
      guard let target = readLink("\(fdDir)/\(name)"),
            target.hasPrefix("socket:["), target.hasSuffix("]")
      else { continue }
      let inode = String(target.dropFirst(8).dropLast())
      if !inode.isEmpty {
        inodes.insert(inode)
      }
    }
    return inodes
  }

  static func readBoundedFile(_ path: String, limit: Int) -> Data? {
    let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var out = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while out.count < limit {
      let want = min(buffer.count, limit - out.count)
      let n = read(fd, &buffer, want)
      if n == 0 {
        break
      }
      if n < 0 {
        if errno == EINTR {
          continue
        }
        return nil
      }
      out.append(contentsOf: buffer[0 ..< n])
    }
    return out
  }

  static func readLink(_ path: String) -> String? {
    var buffer = [CChar](repeating: 0, count: maxPathBytes)
    let length = readlink(path, &buffer, buffer.count - 1)
    guard length > 0, length < buffer.count else { return nil }
    let bytes = buffer.prefix(length).map { UInt8(bitPattern: $0) }
    return String(bytes: bytes, encoding: .utf8)
  }
}

public extension LinuxProcessTable {
  private struct PortQuery {
    let pid: Int32
    let processName: String?
    let inodes: Set<String>
    let maxPorts: Int
    let filterDevServers: Bool
  }

  /// Returns loopback/wildcard TCP `LISTEN` ports owned by `pid` from `/proc/<pid>/fd` + `/proc/net/{tcp,tcp6}`.
  static func listeningPorts(
    pid: Int32,
    maxFDs: Int = 2048,
    maxPorts: Int = ListeningPort.maxPortsPerSession,
    procRoot: String = "/proc",
    filterDevServers: Bool = true
  ) -> [ListeningPort] {
    guard pid > 1 else { return [] }
    let processName = readStat(pid: pid, procRoot: procRoot)?.comm
    if filterDevServers, ListeningPortScanner.isIgnoredProcess(processName) {
      return []
    }
    let inodes = socketInodes(pid: pid, procRoot: procRoot, limit: maxFDs)
    guard !inodes.isEmpty else { return [] }
    let query = PortQuery(
      pid: pid, processName: processName, inodes: inodes, maxPorts: maxPorts, filterDevServers: filterDevServers
    )
    var found: [ListeningPort] = []
    appendListeningPorts(from: "\(procRoot)/net/tcp", ipv6: false, query: query, into: &found)
    if found.count < maxPorts {
      appendListeningPorts(from: "\(procRoot)/net/tcp6", ipv6: true, query: query, into: &found)
    }
    return found
  }

  private static func appendListeningPorts(
    from netPath: String, ipv6: Bool, query: PortQuery, into found: inout [ListeningPort]
  ) {
    guard let data = readBoundedFile(netPath, limit: 2 * 1024 * 1024),
          let text = String(bytes: data, encoding: .utf8)
    else { return }
    for line in text.split(whereSeparator: \.isNewline).dropFirst() {
      guard found.count < query.maxPorts else { return }
      let cols = line.split(whereSeparator: \.isWhitespace)
      guard cols.count >= 10, cols[3] == "0A", query.inodes.contains(String(cols[9])) else { continue }
      let local = cols[1].split(separator: ":")
      guard local.count == 2,
            let port = Int(local[1], radix: 16),
            ListeningPort.validPortRange.contains(port),
            !query.filterDevServers || ListeningPortScanner.isDevServerPort(port: port, processName: query.processName),
            let host = listeningHost(hex: local[0].uppercased(), ipv6: ipv6)
      else { continue }
      if let clean = ListeningPort(port: port, host: host, processName: query.processName, pid: query.pid).sanitized {
        found.append(clean)
      }
    }
  }

  private static func listeningHost(hex: String, ipv6: Bool) -> String? {
    if !ipv6 {
      switch hex {
      case "00000000": return "0.0.0.0"
      case "0100007F": return "127.0.0.1"
      default: return nil
      }
    }
    switch hex {
    case "00000000000000000000000000000000": return "*"
    case "00000000000000000000000001000000": return "::1"
    case "0000000000000000FFFF00000100007F": return "127.0.0.1"
    default: return nil
    }
  }
}
