#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import Synchronization

/// Recognizes Kimi Code (`MoonshotAI/kimi-code`) command lines. Nothing is executed.
///
/// Kimi sets `process.title = "kimi-code"` before it reads its arguments, which overwrites argv: `ps` then shows
/// `kimi-code` without any flag, cut to the length of the original command line (`kimi` when it had no arguments).
/// So a command line alone cannot tell the TUI from `kimi web`; `KimiTerminal` asks the terminal instead.
enum KimiParsers {
  static let binary = "kimi"
  static let processTitle = "kimi-code"

  private static let subcommands: Set<String> = [
    "export", "fork", "provider", "session", "acp", "web", "server", "login", "doctor", "vis", "install-desktop", "app",
    "migrate", "import-sessions", "upgrade", "update", "help",
  ]

  private static let nonInteractiveFlags: Set<String> = ["-h", "--help", "-V", "--version", "-p", "--prompt", "--print"]

  private static let valueFlags: Set<String> = [
    "-m", "--model", "--output-format", "--skills-dir", "--agent", "--agent-file", "--add-dir", "--file",
    "--environment", "--environment-cwd", "--worktree-base",
  ]

  static func isScriptPath(_ script: String) -> Bool {
    (script as NSString).lastPathComponent == binary || script.contains("@moonshot-ai/kimi-code/")
  }

  /// The title Kimi gives its process, or the part of it that fitted in the original argv.
  static func isTitle(_ executable: String) -> Bool {
    executable.count >= binary.count && processTitle.hasPrefix(executable)
  }

  /// True for the TUI, or for a process whose title hides its arguments.
  static func isInteractive(_ command: String) -> Bool {
    let tokens = command.split(whereSeparator: \.isWhitespace).map(String.init)
    guard let first = tokens.first else { return false }
    let executable = (first as NSString).lastPathComponent
    if isTitle(executable) {
      return allowsTUI(tokens.dropFirst())
    }
    guard executable == "node" || executable == "bun",
          let script = tokens.dropFirst().firstIndex(where: { !$0.hasPrefix("-") }), isScriptPath(tokens[script])
    else { return false }
    return allowsTUI(tokens[(script + 1)...])
  }

  private static func allowsTUI(_ arguments: ArraySlice<String>) -> Bool {
    var index = arguments.startIndex
    while index < arguments.endIndex {
      let token = arguments[index]
      if nonInteractiveFlags.contains(token) || token.hasPrefix("--prompt=") {
        return false
      }
      // Hidden helpers start with two underscores (`__plugin_run_node`, `__update_download`).
      if subcommands.contains(token) || token.hasPrefix("__") {
        return false
      }
      index += valueFlags.contains(token) ? 2 : 1
    }
    return true
  }

  /// kimi-code's own session id shape (`SESSION_ID_RE`). It becomes a path component, so nothing else passes.
  static func isSessionID(_ value: String) -> Bool {
    value.utf8.count <= 128 && value.wholeMatch(of: /session_[A-Za-z0-9._\-]+/) != nil
  }

  /// The session in the command Kimi reports for resuming itself (OSC 7577): `kimi -r <session id>`.
  static func resumedSession(_ argv: [String]) -> String? {
    guard argv.count == 3, (argv[0] as NSString).lastPathComponent == binary, argv[1] == "-r",
          isSessionID(argv[2]) else { return nil }
    return argv[2]
  }
}

/// Whether a Kimi process is the TUI. Its command line cannot say so (see `KimiParsers`), but the TUI puts its
/// terminal in raw mode, while `kimi web`, `kimi -p` and the other commands leave it in line mode.
enum KimiTerminal {
  // How far the time below can lag behind the real last input. Linux only updates it every eight seconds.
  #if os(Linux)
    static let inputTimeLag: TimeInterval = 8
  #else
    static let inputTimeLag: TimeInterval = 0
  #endif

  /// When the process's terminal was last read from, which is when the user (or Tamok) last typed in it.
  static func lastInput(_ pid: Int32) -> Date? {
    guard let info = HookProgramTerminal.foreground(pid), let path = ZmxScreenSizeReader.path(for: info.ttyDevice)
    else { return nil }
    var file = stat()
    guard lstat(path, &file) == 0, file.st_mode & S_IFMT == S_IFCHR, file.st_rdev == info.ttyDevice else { return nil }
    #if canImport(Darwin)
      let time = file.st_atimespec
    #else
      let time = file.st_atim
    #endif
    return Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9)
  }

  /// Processes once seen in raw mode, by pid with their start time. The TUI returns to line mode while the user
  /// writes in an external editor (Ctrl-G), and is still the TUI.
  private static let known = Mutex<[Int32: UInt64]>([:])

  /// Nil when the process or its terminal cannot be inspected. The terminal is only opened for reading its mode.
  static func isInteractive(_ pid: Int32) -> Bool? {
    guard let facts = KernelProcess.facts(pid) else { return nil }
    guard let info = HookProgramTerminal.foreground(pid) else { return false }
    let started = facts.startSeconds * 1_000_000 + facts.startMicros
    if known.withLock({ $0[pid] == started }) {
      return true
    }
    guard let isRaw = isRaw(info) else { return nil }
    if isRaw {
      known.withLock { known in
        if known.count >= 64 {
          known = known.filter { KernelProcess.facts($0.key) != nil }
        }
        known[pid] = started
      }
    }
    return isRaw
  }

  private static func isRaw(_ info: HookProgramTerminal.ForegroundInfo) -> Bool? {
    guard let path = ZmxScreenSizeReader.path(for: info.ttyDevice) else { return nil }
    let fd = open(path, O_RDONLY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC | O_NOFOLLOW)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var file = stat()
    var mode = termios()
    guard fstat(fd, &file) == 0, file.st_mode & S_IFMT == S_IFCHR, file.st_rdev == info.ttyDevice,
          tcgetattr(fd, &mode) == 0 else { return nil }
    return mode.c_lflag & tcflag_t(ICANON) == 0
  }
}

extension ScreenDialog {
  /// Key hints of Kimi Code's panels and pickers (`apps/kimi-code/src/tui/components/dialogs`). Text typed into one
  /// answers it or fills a search field. Question options look like `→ [1] Label`, which `parse` does not read.
  /// "Esc cancel" without "to" is Kimi's own wording. The first parts matter too: a narrow terminal cuts the end off.
  private static let kimiHints = [
    "↑↓ navigate", "↑↓ select  ", "↑/↓ select · ", "↑↓ reorder · ", "↑↓ to switch", "←→ switch · ", "←→ choose · ",
    "Tab switch · ", "Tab next field · ", "Tab toggle provider · ", "Type feedback · ", "type answer  ",
    "Enter to submit  ·  ", "Enter submit · ", "Enter select", "esc back to ", "Esc cancel", "esc cancel", "Esc exit",
    "Apply ↵",
  ]

  /// Only for a Kimi session's screen: another agent can print these words in an answer. A panel is at the bottom,
  /// with at most its border, the status line and queued messages below the hint.
  static func showsKimiPanel(_ screen: String) -> Bool {
    screen.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }.suffix(8).contains { line in
      kimiHints.contains { line.contains($0) }
    }
  }
}
