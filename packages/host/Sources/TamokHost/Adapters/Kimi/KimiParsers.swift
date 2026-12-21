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
}

/// Whether a Kimi process is the TUI. Its command line cannot say so (see `KimiParsers`), but the TUI puts its
/// terminal in raw mode, while `kimi web`, `kimi -p` and the other commands leave it in line mode.
enum KimiTerminal {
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
  /// Whether Kimi Code's screen takes ordinary text: its input box is there (`│ > `). Every panel, picker and prompt
  /// replaces that box, and many of them answer to a digit or take text as a search. In shell mode the box starts
  /// with `!` instead, and a message would run as a command. The welcome box and old messages are above the box;
  /// only its completion list and the status line are below. A panel starts with a full-width rule.
  static func takesKimiInput(_ screen: String) -> Bool {
    let lines = screen.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
    guard let top = lines.lastIndex(where: { $0.hasPrefix("╭") }), top + 1 < lines.count,
          lines[top + 1].hasPrefix("│ >"),
          let bottom = lines[top...].firstIndex(where: { $0.hasPrefix("╰") }) else { return false }
    return !lines[bottom...].contains { $0.count >= 12 && $0.allSatisfy { $0 == "─" } }
  }
}
