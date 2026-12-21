import Darwin
import Foundation
import Synchronization

nonisolated extension LocalTitleProcess {
  /// Kimi processes once seen in raw mode, by pid with their start time.
  private static let knownKimis = Mutex<[Int32: TimeInterval]>([:])

  /// The TUI returns to line mode while the user writes in an external editor, and is still the TUI.
  static func isKimiTUI(_ info: proc_bsdinfo, started: TimeInterval) -> Bool {
    let pid = Int32(info.pbi_pid)
    return knownKimis.withLock { known in
      if known[pid] == started {
        return true
      }
      guard isRawTerminal(dev_t(bitPattern: info.e_tdev)) else { return false }
      if known.count >= 64 {
        known.removeAll()
      }
      known[pid] = started
      return true
    }
  }

  /// Kimi Code hides its arguments behind the title `kimi-code`, also for `kimi web` and `kimi -p`. Only its TUI puts
  /// the terminal in raw mode. The terminal is opened just to read that mode.
  static func isRawTerminal(_ device: dev_t) -> Bool {
    var name = [CChar](repeating: 0, count: 64)
    guard devname_r(device, S_IFCHR, &name, Int32(name.count)) != nil,
          let tty = String(bytes: name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), encoding: .utf8),
          tty.wholeMatch(of: /ttys[0-9]{3,10}/) != nil else { return false }
    let fd = open("/dev/" + tty, O_RDONLY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC | O_NOFOLLOW)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    var mode = termios()
    return tcgetattr(fd, &mode) == 0 && mode.c_lflag & tcflag_t(ICANON) == 0
  }
}
