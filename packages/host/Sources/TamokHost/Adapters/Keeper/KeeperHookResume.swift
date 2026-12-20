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

/// Deliver a resume report through the pane's private datagram socket. Hooks can run without a tty.
enum KeeperHookResume {
  struct Owner {
    let agent: StartAgent
    let executable: String
    let pid: pid_t

    static func find(_ agent: StartAgent) -> Self? {
      guard let executable = ExecutableLocator.find(agent.rawValue), let pid = ancestor(executable) else { return nil }
      return Self(agent: agent, executable: executable, pid: pid)
    }
  }

  static func capture(agent name: String, event: String, body: Data, env: [String: String]) {
    guard let pane = env["TAMOK_KEEPER_PANE"], let token = env["OSC7577_TOKEN"], token.utf8.count == 32,
          let agent = StartAgent(rawValue: name), [.claude, .codex].contains(agent),
          let home = env["TAMOK_KEEPER_INITIAL_HOME"], env["HOME"] == home,
          env[agent == .claude ? "CLAUDE_CONFIG_DIR" : "CODEX_HOME"] == nil,
          ["SessionStart", "UserPromptSubmit", "Stop"].contains(event),
          let payload = JSONLines.object(body), payload["hook_event_name"] as? String == event,
          payload["agent_id"] == nil, payload["parent_session_id"] == nil,
          let owner = Owner.find(agent),
          KeeperDirectory(path: pane).isAvailable,
          let report = sessionReport(
            owner: owner, event: event, payload: payload, home: home, token: token
          ) else { return }
    send(report, to: pane + "/resume.sock")
  }

  /// Both transports identify the same session and sign exactly the same argument vector.
  static func sessionReport(
    owner: Owner, event: String, payload: [String: Any], home: String, token: String
  ) -> Data? {
    guard let cwd = payload["cwd"] as? String, cwd.hasPrefix("/"), cwd.utf8.count < 1024,
          cwd.rangeOfCharacter(from: .controlCharacters) == nil,
          owner.executable.rangeOfCharacter(from: .controlCharacters) == nil,
          let session = payload["session_id"] as? String, let id = UUID(uuidString: session),
          let args = arguments(agent: owner.agent, executable: owner.executable, session: id)
    else { return nil }
    if event != "SessionStart" {
      guard transcriptMatches(
        agent: owner.agent, home: home, cwd: cwd, session: id, path: payload["transcript_path"] as? String
      ) else { return nil }
    }
    return report(pid: owner.pid, time: Int64(Date().timeIntervalSince1970), token: token, cwd: cwd, argv: args)
  }

  /// Constrain the hook hint to the agent's store, then check its header on the opened descriptor.
  /// Never enumerate the user's other conversations in a synchronous command hook.
  static func transcriptMatches(agent: StartAgent, home: String, cwd: String, session: UUID, path: String?) -> Bool {
    guard let path, path.utf8.count < 4096 else { return false }
    let id = session.uuidString.lowercased()
    switch agent {
    case .claude:
      guard path == home + "/.claude/projects/" + ClaudeParsers.projectSlug(cwd: cwd) + "/" + id + ".jsonl"
      else { return false }
    case .codex:
      let root = home + "/.codex/sessions/"
      guard path.hasPrefix(root),
            path.dropFirst(root.count)
              .wholeMatch(of: /[0-9]{4}\/[0-9]{2}\/[0-9]{2}\/rollout-[A-Za-z0-9-]+\.jsonl/) != nil,
            CodexParsers.threadID(fromRolloutName: path) == id else { return false }
    case .opencode, .pi: return false
    }
    let fd = PlatformFile.openNoFollowAny(path, flags: O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { return false }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFREG,
          let head = try? handle.read(upToCount: 512 * 1024) else { return false }
    if agent == .codex {
      guard let end = head.firstIndex(of: 10) else { return false }
      return CodexEnricher.isRootRollout(head[..<end], thread: session, cwd: cwd)
    }
    return JSONLines.objects(head, maxLineBytes: 512 * 1024).contains {
      $0["sessionId"] as? String == id && $0["cwd"] as? String == cwd && $0["isSidechain"] as? Bool != true
    }
  }

  static func arguments(agent: StartAgent, executable: String, session: UUID) -> [String]? {
    switch agent {
    case .claude: [executable, "--resume", session.uuidString.lowercased()]
    case .codex: [executable, "resume", session.uuidString.lowercased()]
    case .opencode, .pi: nil
    }
  }

  static func report(pid: pid_t, time: Int64, token: String, cwd: String, argv: [String]?) -> Data {
    func base64(_ value: String) -> String {
      Data(value.utf8).base64EncodedString()
    }
    var body = "pid=\(pid):time=\(time):"
    if let argv {
      body += "argv=" + argv.map(base64).joined(separator: ",") + ":cwd=" + base64(cwd)
    } else {
      body += "clear=1"
    }
    let hash = SHA256.hash(data: Data((body + ":" + token).utf8))
    return Data((body + ":mac=" + hash.map { String(format: "%02x", $0) }.joined()).utf8)
  }

  private static func ancestor(_ executable: String) -> pid_t? {
    guard let image = FileAccessPolicy.realPath(executable) else { return nil }
    var pid = getppid()
    for _ in 0 ..< 16 where pid > 1 {
      #if os(macOS)
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_uid == geteuid() else { return nil }
        let parent = pid_t(info.pbi_ppid)
      #elseif os(Linux)
        guard let stat = LinuxProcessTable.readStat(pid: pid),
              LinuxProcessTable.readUID(pid: pid) == geteuid() else { return nil }
        let parent = stat.ppid
      #else
        return nil
      #endif
      if PlatformProcess.executablePath(pid: pid) == image {
        return pid
      }
      pid = parent
    }
    return nil
  }

  private static func send(_ report: Data, to path: String) {
    var address = sockaddr_un()
    guard report.count <= 4096, path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { return }
    let fd = socket(AF_UNIX, PlatformSocket.dgram, 0)
    guard fd >= 0 else { return }
    defer { close(fd) }
    address.sun_family = sa_family_t(AF_UNIX)
    #if canImport(Darwin)
      address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    #endif
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
    withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
        _ = report.withUnsafeBytes {
          sendto(
            fd, $0.baseAddress, $0.count, Int32(MSG_DONTWAIT) | PlatformSocket.sendNoSignalFlags,
            socketAddress, socklen_t(MemoryLayout<sockaddr_un>.size)
          )
        }
      }
    }
  }
}
