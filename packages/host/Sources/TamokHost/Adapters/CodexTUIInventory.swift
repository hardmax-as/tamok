#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation

/// Registrations from the shared daemon, including threads that could invalidate a unique match.
struct CodexTUIInventory: Equatable, Sendable {
  enum Registration: Equatable, Sendable {
    case connected(String)
    case ambiguous
  }

  var ports: [UInt16: Registration] = [:]
  static let limit = 32

  static func completePage(_ response: JSONValue, limit: Int) throws -> [JSONValue] {
    guard response["nextCursor"] == .null, let data = response["data"]?.arrayValue, data.count <= limit
    else { throw URLError(.cannotParseResponse) }
    return data
  }

  static func threadIDs(_ response: JSONValue) throws -> Set<String> {
    let data = try completePage(response, limit: limit)
    let ids = Set(data.compactMap { value -> String? in
      guard let id = value.stringValue, UUID(uuidString: id)?.uuidString.lowercased() == id else { return nil }
      return id
    })
    guard ids.count == data.count else { throw URLError(.cannotParseResponse) }
    return ids
  }

  mutating func record(_ response: JSONValue, thread: String) throws {
    for item in try Self.completePage(response, limit: 2) {
      let prefix = "http://127.0.0.1:"
      guard item["name"] == .string("codex_tui"), let origin = item["httpOrigin"]?.stringValue,
            origin.hasPrefix(prefix), let port = UInt16(origin.dropFirst(prefix.count)), port > 0,
            origin == prefix + String(port) else { throw URLError(.cannotParseResponse) }
      // A second thread (including a child), plugin or inactive registration vetoes this port.
      let local = item["runtimeStatus"] == .string("connected") && item["pluginId"] == .null &&
        item["environmentId"] == .null
      ports[port] = local && ports[port] == nil ? .connected(thread) : .ambiguous
    }
  }

  func binding(listeners: Set<UInt16>) -> (thread: String, port: UInt16)? {
    let registered = listeners.filter { ports[$0] != nil }
    guard registered.count == 1, let port = registered.first, case let .connected(id) = ports[port] else { return nil }
    return (id, port)
  }

  /// Only the foreground job's own IPv4 loopback TCP listening descriptors can prove a binding.
  static func listeners(pid: Int32) -> Set<UInt16> {
    #if os(macOS)
      var process = proc_bsdinfo()
      let length = Int32(MemoryLayout.size(ofValue: process))
      guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &process, length) == length, process.pbi_uid == getuid(),
            process.pbi_status != SSTOP, process.e_tdev != UInt32.max, process.e_tpgid > 0,
            process.pbi_pgid == process.e_tpgid else { return [] }
      let stride = MemoryLayout<proc_fdinfo>.stride
      let size = Int(proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0))
      guard size > 0, size < 8192 * stride else { return [] }
      var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: size / stride + 16)
      let bytes = fds.withUnsafeMutableBytes { buffer in
        proc_pidinfo(pid, PROC_PIDLISTFDS, 0, buffer.baseAddress, Int32(buffer.count))
      }
      guard bytes > 0, Int(bytes) % stride == 0, Int(bytes) < fds.count * stride else { return [] }
      var ports = Set<UInt16>()
      for fd in fds.prefix(Int(bytes) / stride) where fd.proc_fdtype == PROX_FDTYPE_SOCKET {
        var socket = socket_fdinfo()
        let length = Int32(MemoryLayout.size(ofValue: socket))
        guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, &socket, length) == length else { return [] }
        let tcp = socket.psi.soi_proto.pri_tcp
        guard socket.psi.soi_kind == SOCKINFO_TCP, tcp.tcpsi_state == TSI_S_LISTEN,
              tcp.tcpsi_ini.insi_vflag & UInt8(INI_IPV4) != 0,
              tcp.tcpsi_ini.insi_laddr.ina_46.i46a_addr4.s_addr == UInt32(INADDR_LOOPBACK).bigEndian,
              let port = UInt16(exactly: tcp.tcpsi_ini.insi_lport) else { continue }
        ports.insert(UInt16(bigEndian: port))
      }
      return ports
    #elseif os(Linux)
      guard let stat = LinuxProcessTable.readStat(pid: pid),
            LinuxProcessTable.readUID(pid: pid) == getuid(),
            !stat.isStopped, stat.ttyNr > 0, stat.tpgid > 0, stat.pgrp == stat.tpgid
      else { return [] }
      return LinuxProcessTable.listeningLoopbackIPv4Ports(pid: pid)
    #else
      _ = pid
      return []
    #endif
  }
}

extension CodexEnricher {
  nonisolated func ownsTUIListener(_ pid: Int32, port: UInt16) -> Bool {
    configuration.tuiListeners(pid).contains(port)
  }

  func tuiBindings(processes: [CodexProcess]) async -> [Int32: (thread: String, port: UInt16)] {
    guard !processes.isEmpty, processes.count <= CodexTUIInventory.limit else { return [:] }
    var listeners: [Int32: Set<UInt16>] = [:]
    for pid in Set(processes.map(\.pid)) {
      let ports = configuration.tuiListeners(pid)
      if !ports.isEmpty {
        listeners[pid] = ports
      }
    }
    guard !listeners.isEmpty else { return [:] }
    // One bounded census for all eligible PIDs in this pass. A TUI can switch threads on the same port.
    let inventory = await configuration.tuiInventory(configuration.baseDirectory)
    var bindings: [Int32: (thread: String, port: UInt16)] = [:]
    for (pid, before) in listeners {
      guard let binding = inventory.binding(listeners: before),
            inventory.binding(listeners: configuration.tuiListeners(pid))?.port == binding.port else { continue }
      bindings[pid] = binding
    }
    return bindings
  }

  func addTUIPaths(
    _ bindings: [Int32: (thread: String, port: UInt16)], processes: [CodexProcess],
    rollouts: [Rollout], paths: inout [Int32: Set<String>]
  ) {
    for process in processes {
      guard let binding = bindings[process.pid], let uuid = UUID(uuidString: binding.thread) else { continue }
      let candidates = rollouts.filter { $0.meta.id == binding.thread }
      guard candidates.count == 1, let row = candidates.first,
            CodexParsers.threadID(fromRolloutName: row.path) == binding.thread,
            isTUIRoot(row.path, thread: uuid, cwd: process.cwd) else { continue }
      paths[process.pid] = [row.path]
    }
  }

  private func isTUIRoot(_ path: String, thread: UUID, cwd: String) -> Bool {
    guard let head = BoundedFile.open(beneath: configuration.baseDirectory, file: URL(filePath: path), {
      $0.firstLine(maxBytes: 1024 * 1024)
    }) else { return false }
    return Self.isRootRollout(head, thread: thread, cwd: cwd, requireUserThread: true)
  }

  func verifyTUI(
    _ selection: CodexTUISelection,
    processes: [CodexProcess], writers: [Int32: Set<String>]
  ) async -> [Int32: AgentEnrichment] {
    let process = selection.process, thread = selection.thread, port = selection.port
    guard processes.contains(process), writers[process.pid, default: []].isEmpty,
          let id = UUID(uuidString: thread), isTUIRoot(selection.path, thread: id, cwd: process.cwd) else { return [:] }
    let direct = sessionWriterPaths(writers)
    guard !processes.contains(where: { other in
      other.pid != process.pid && other.claimedThreads(writablePaths: direct[other.pid])?.contains(thread) == true
    }) else { return [:] }
    let bindings = await tuiBindings(processes: processes.filter { writers[$0.pid, default: []].isEmpty })
    let claims = bindings.filter { $0.value.thread == thread }
    guard claims.count == 1, claims[process.pid]?.port == port else { return [:] }
    var verified = AgentEnrichment(
      agent: .codex, agentSessionID: thread, state: .unknown, statusSource: .stateFile, cwd: process.cwd
    )
    verified.codexTUIPort = port
    return [process.pid: verified]
  }
}
