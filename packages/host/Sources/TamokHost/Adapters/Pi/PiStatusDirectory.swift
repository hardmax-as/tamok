#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol

/// Pi keeps the published inode open. Verify that lease even if the writer crashed and its PID was reused.
struct PiStatusDirectory: Sendable {
  let path: String

  static func configured() -> Self? {
    let agent = ProcessInfo.processInfo.environment["PI_CODING_AGENT_DIR"] ?? "~/.pi/agent"
    let expanded = (agent as NSString).expandingTildeInPath
    guard expanded.hasPrefix("/"), let root = FileAccessPolicy.realPath(expanded + "/extensions") else { return nil }
    return Self(path: root + "/tamok-status")
  }

  private func openDirectory() -> PlatformDirent.Directory? {
    let fd = PlatformFile.openNoFollowAny(path, flags: O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    var st = stat()
    guard fstat(fd, &st) == 0, st.st_uid == geteuid(), st.st_mode & 0o777 == 0o700,
          fstatat(fd, "index.ts", &st, AT_SYMLINK_NOFOLLOW) == 0, st.st_mode & S_IFMT == S_IFLNK,
          let directory = fdopendir(fd) else { close(fd); return nil }
    return directory
  }

  var installed: Bool {
    guard let dir = openDirectory() else { return false }
    closedir(dir)
    return true
  }

  func reports() -> [String: PiStatusReport] {
    guard let dir = openDirectory() else { return [:] }
    defer { closedir(dir) }
    var candidates: [PiStatusReport] = []
    let deadline = ContinuousClock.now + .milliseconds(200)
    var scanned = 0
    while let entry = readdir(dir) {
      scanned += 1
      guard scanned <= 4096, candidates.count < 128, ContinuousClock.now < deadline else {
        DiscoveryCoverage.incomplete()
        return [:]
      }
      guard entry.pointee.d_type == DT_REG else { continue }
      let name = PlatformDirent.name(entry)
      guard let name, name.hasPrefix("live-"), name.hasSuffix(".json"),
            let file = PiSessionFile(path + "/" + name, cap: 1024), let data = file.read(until: deadline),
            let report = try? JSONDecoder().decode(PiStatusReport.self, from: data), report.version == 1,
            PiHistory.validID(report.session), name.hasPrefix("live-\(report.pid)-"),
            report.date <= Date.now + 5, report.at > 0, report.owns(file) else { continue }
      candidates.append(report)
    }
    return Dictionary(grouping: candidates, by: \.session).compactMapValues { $0.count == 1 ? $0.first : nil }
  }
}

struct PiStatusReport: Decodable {
  enum Run: String, Decodable {
    case initialIdle = "session_idle", initialBusy = "session_busy"
    case start = "agent_start", end = "agent_end", settled = "agent_settled"
  }

  enum Prompt: String, Decodable { case select, input, confirm }

  var state: SessionState {
    switch prompt {
    case .select, .input: .needsYou(reason: .question)
    case .confirm: .needsYou(reason: .permission)
    case nil: run == .initialIdle || run == .settled ? .idle : .working
    }
  }

  let version: Int
  let session: String
  let pid: Int32
  let fd: Int32
  let run: Run
  let prompt: Prompt?
  let at: Int64

  var date: Date {
    Date(timeIntervalSince1970: Double(at) / 1000)
  }

  func owns(_ file: PiSessionFile) -> Bool {
    guard pid > 0, fd >= 0 else { return false }
    #if os(macOS)
      var info = vnode_fdinfo()
      let size = Int32(MemoryLayout.size(ofValue: info))
      guard proc_pidfdinfo(pid, fd, PROC_PIDFDVNODEINFO, &info, size) == size else { return false }
      return info.pfi.fi_openflags & UInt32(FWRITE) != 0
        && info.pvi.vi_stat.vst_dev == UInt32(bitPattern: file.stamp.device)
        && info.pvi.vi_stat.vst_ino == file.stamp.inode
    #elseif os(Linux)
      var info = stat()
      guard stat("/proc/\(pid)/fd/\(fd)", &info) == 0,
            info.st_dev == file.stamp.device, info.st_ino == file.stamp.inode,
            let fdInfo = LinuxProcessTable.readBoundedFile("/proc/\(pid)/fdinfo/\(fd)", limit: 4096),
            let text = String(bytes: fdInfo, encoding: .utf8)
      else { return false }
      for line in text.split(separator: "\n") where line.hasPrefix("flags:") {
        let octal = line.dropFirst("flags:".count).trimmingCharacters(in: .whitespaces)
        if let flags = Int32(octal, radix: 8) {
          return (flags & O_ACCMODE) == O_WRONLY || (flags & O_ACCMODE) == O_RDWR
        }
      }
      return false
    #else
      return false
    #endif
  }
}
