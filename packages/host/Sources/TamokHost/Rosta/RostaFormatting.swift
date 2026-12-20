import Foundation

/// Shell completion generators (`rosta completions`) and ANSI/HTML text utilities.
enum RostaCompletions {
  static func script(for shell: String) throws -> String {
    switch shell {
    case "bash": bashScript
    case "zsh": zshScript
    case "fish": fishScript
    default: throw RostaError("Unsupported shell '\(shell)'. Expected bash, zsh, or fish.")
    }
  }

  private static let allCommands = [
    "ls", "list", "new", "attach", "split", "layout", "history", "send", "run", "wait", "tail",
    "print", "write", "detach", "kill", "get", "set", "clear", "print-env",
    "completions", "version", "help",
  ].joined(separator: " ")

  private static let sessionCommands = [
    "attach", "a", "split", "history", "hi", "send", "s", "run", "r", "wait", "w",
    "tail", "t", "print", "p", "write", "wr", "detach", "d", "kill", "k",
    "get", "set", "clear", "print-env",
  ]

  private static var bashScript: String {
    let pipeList = sessionCommands.joined(separator: "|")
    return """
    _rosta_completions() {
      local cur words cword
      cur="${COMP_WORDS[COMP_CWORD]}"
      local cmds="\(allCommands)"
      if [[ ${COMP_CWORD} -eq 1 ]]; then
        COMPREPLY=( $(compgen -W "${cmds}" -- "${cur}") )
        return 0
      fi
      case "${COMP_WORDS[1]}" in
        \(pipeList))
          local sessions
          sessions="$(rosta ls --short 2>/dev/null)"
          COMPREPLY=( $(compgen -W "${sessions}" -- "${cur}") )
          return 0
          ;;
        completions|c)
          COMPREPLY=( $(compgen -W "bash zsh fish" -- "${cur}") )
          return 0
          ;;
      esac
    }
    complete -F _rosta_completions rosta
    """
  }

  private static var zshScript: String {
    let pipeList = sessionCommands.joined(separator: "|")
    return """
    #compdef rosta

    _rosta_sessions() {
      local -a sessions
      sessions=(${(f)"$(rosta ls --short 2>/dev/null)"})
      _describe 'sessions' sessions
    }

    _rosta() {
      local -a commands
      commands=(
        'ls:List live sessions'
        'list:List live sessions'
        'new:Create a detached session'
        'attach:Attach to or create a session'
        'split:Attach multiple sessions in split panes'
        'layout:Save and restore pane layouts across restarts'
        'history:Read session history or screen'
        'send:Send raw bytes to a session'
        'run:Run a command in a session and propagate exit code'
        'wait:Wait for detached runs to complete'
        'tail:Follow live session output read-only'
        'print:Inject display-only text into a session'
        'write:Write stdin to a file relative to session cwd'
        'detach:Detach the active controller from a session'
        'kill:Terminate one or more sessions'
        'get:Get session labels'
        'set:Set session labels'
        'clear:Clear session labels'
        'print-env:Print tracked session environment'
        'completions:Emit shell completion script'
        'version:Print rosta version and paths'
        'help:Show usage help'
      )
      if (( CURRENT == 2 )); then
        _describe 'command' commands
        return
      fi
      case "$words[2]" in
        \(pipeList))
          _rosta_sessions
          ;;
        completions|c)
          _values 'shell' bash zsh fish
          ;;
      esac
    }

    _rosta "$@"
    """
  }

  private static var fishScript: String {
    let spaceList = sessionCommands.joined(separator: " ")
    return """
    complete -c rosta -f
    complete -c rosta -n '__fish_use_subcommand' -a '\(allCommands)'
    complete -c rosta -n '__fish_seen_subcommand_from \(spaceList)' -a '(rosta ls --short 2>/dev/null)'
    complete -c rosta -n '__fish_seen_subcommand_from completions c' -a 'bash zsh fish'
    """
  }
}

/// ANSI stripping and safe HTML escaping for `rosta history` and `rosta tail`.
enum RostaText {
  /// Strips CSI, OSC, DCS/APC/PM/SOS, and two-byte ESC sequences cleanly while preserving printable UTF-8, newlines,
  /// and blank-cell spacing encoded by Ghostty VT snapshots as CSI CUF (`ESC[1C`, `ESC[nC`).
  static func stripANSI(_ raw: Data) -> String {
    let bytes = Array(raw)
    var out: [UInt8] = []
    out.reserveCapacity(bytes.count)
    var i = 0
    while i < bytes.count {
      let b = bytes[i]
      if b == 0x1B {
        i = skipEscape(bytes, from: i, output: &out)
      } else if b == 0x0D {
        i += 1
      } else {
        if b == 0x0A || b == 0x09 || b >= 0x20 {
          out.append(b)
        }
        i += 1
      }
    }
    return String(bytes: out, encoding: .utf8) ?? ""
  }

  private static func skipEscape(_ bytes: [UInt8], from start: Int, output: inout [UInt8]) -> Int {
    let next = start + 1
    guard next < bytes.count else { return bytes.count }
    switch bytes[next] {
    case 0x5B:
      return skipCSI(bytes, from: next + 1, output: &output)
    case 0x5D, 0x50, 0x58, 0x5E, 0x5F:
      return skipStringTerminated(bytes, from: next + 1)
    case 0x20 ... 0x2F:
      return skipIntermediate(bytes, from: next + 1)
    default:
      return min(bytes.count, next + 1)
    }
  }

  private static func skipCSI(_ bytes: [UInt8], from start: Int, output: inout [UInt8]) -> Int {
    var idx = start
    var count = 0
    var hasDigits = false
    var digitsOnly = true
    while idx < bytes.count {
      let byte = bytes[idx]
      if (0x40 ... 0x7E).contains(byte) {
        // Ghostty VT snapshots emit CSI CUF (`ESC[1C`, `ESC[NC`) for blank cells between styled runs.
        if byte == 0x43, digitsOnly {
          let spaces = min(max(hasDigits ? count : 1, 1), 16)
          for _ in 0 ..< spaces {
            output.append(0x20)
          }
        }
        return idx + 1
      }
      if (0x30 ... 0x39).contains(byte), digitsOnly {
        hasDigits = true
        count = min(count * 10 + Int(byte - 0x30), 64)
      } else {
        digitsOnly = false
      }
      idx += 1
    }
    return bytes.count
  }

  private static func skipStringTerminated(_ bytes: [UInt8], from start: Int) -> Int {
    var idx = start
    while idx < bytes.count {
      if bytes[idx] == 0x07 {
        return idx + 1
      }
      if bytes[idx] == 0x1B, idx + 1 < bytes.count, bytes[idx + 1] == 0x5C {
        return idx + 2
      }
      idx += 1
    }
    return bytes.count
  }

  private static func skipIntermediate(_ bytes: [UInt8], from start: Int) -> Int {
    var idx = start
    while idx < bytes.count, (0x20 ... 0x2F).contains(bytes[idx]) {
      idx += 1
    }
    return min(bytes.count, idx + 1)
  }

  static func htmlEscape(_ text: String) -> String {
    var result = ""
    result.reserveCapacity(text.count)
    for ch in text {
      switch ch {
      case "&": result += "&amp;"
      case "<": result += "&lt;"
      case ">": result += "&gt;"
      case "\"": result += "&quot;"
      case "'": result += "&#39;"
      default: result.append(ch)
      }
    }
    return result
  }

  static func wrapHTML(_ plain: String) -> String {
    "<pre class=\"rosta-history\">\(htmlEscape(plain))</pre>\n"
  }
}

struct RostaError: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) {
    self.description = description
  }
}
