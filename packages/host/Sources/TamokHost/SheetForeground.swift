#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation

/// The foreground job discovered on a local terminal. Recheck its tty, process group and birth time on delivery.
struct SheetForeground: Equatable, Sendable {
  let pid: Int32
  let tty: dev_t
  let seconds: UInt64
  let micros: UInt64
  let image: String

  init?(pid: Int32, terminal: Int32) {
    guard let info = HookProgramTerminal.foreground(pid), info.processGroup == pid,
          ZmxScreenSizeReader.device(shellPID: terminal) == info.ttyDevice,
          let image = PlatformProcess.executablePath(pid: pid) else { return nil }
    self.pid = pid
    tty = info.ttyDevice
    seconds = info.startSeconds
    micros = info.startMicros
    self.image = image
  }
}

extension SheetRecipient {
  static func foreground(
    match: AgentProcessMatch?, terminal: Int32?, nativeID: String?, shell: UUID? = nil
  ) -> Self? {
    guard let match, let terminal, let job = SheetForeground(
      pid: match.agentPid ?? match.foregroundPid ?? match.shellPid, terminal: terminal
    ) else { return nil }
    return Self(nativeID: nativeID, shell: shell, foreground: job)
  }
}
