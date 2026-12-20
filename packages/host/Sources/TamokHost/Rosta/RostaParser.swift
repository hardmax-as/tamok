import Foundation

/// Hand-written argument parser for `rosta` / `tamok-host rosta` (no external parser dependency).
extension RostaCommandLine {
  enum ParsedCommand: Equatable {
    case help
    case version
    case completions(shell: String)
    case list(short: Bool, json: Bool)
    case new(RostaCreate.Options)
    case attach(RostaCreate.Options)
    case history(name: String, options: RostaHistoryOptions)
    case send(name: String, textArgs: [String])
    case runCmd(name: String, detach: Bool, forceStdin: Bool, command: [String])
    case wait(names: [String])
    case tail(names: [String])
    case displayPrint(name: String, textArgs: [String])
    case write(name: String, filePath: String)
    case detach(name: String)
    case kill(names: [String], force: Bool)
    case getLabel(name: String, key: String?)
    case setLabels(name: String, assignments: [String])
    case clearLabels(name: String)
    case printEnv(name: String, key: String?, shellQuote: Bool)
    case layout(LayoutSubcommand)
    case split(SplitOptions)
  }

  struct UsageError: Error {
    let message: String
  }

  static func parse(_ arguments: [String]) throws -> ParsedCommand {
    guard let verb = arguments.first else {
      throw UsageError(message: "")
    }
    let rest = Array(arguments.dropFirst())
    if let parsed = try parseUtilityCommand(verb: verb, rest: rest) {
      return parsed
    }
    if let parsed = try parseLifecycleCommand(verb: verb, rest: rest) {
      return parsed
    }
    if let parsed = try parseMetadataCommand(verb: verb, rest: rest) {
      return parsed
    }
    if verb == "layout" {
      return try parseLayoutCommand(rest)
    }
    if verb == "split" {
      return try parseSplitCommand(rest)
    }
    throw UsageError(message: "unknown command '\(verb)'.")
  }

  private static func parseUtilityCommand(verb: String, rest: [String]) throws -> ParsedCommand? {
    switch verb {
    case "-h", "--help", "help":
      guard rest.isEmpty else { throw UsageError(message: "help takes no arguments.") }
      return .help
    case "version", "v", "--version":
      guard rest.isEmpty else { throw UsageError(message: "version takes no arguments.") }
      return .version
    case "completions", "c":
      guard rest.count == 1 else { throw UsageError(message: "completions requires <bash|zsh|fish>.") }
      return .completions(shell: rest[0])
    case "ls", "list", "l":
      return try parseList(rest)
    default:
      return nil
    }
  }

  private static func parseLifecycleCommand(verb: String, rest: [String]) throws -> ParsedCommand? {
    switch verb {
    case "new": return try .new(parseCreateOptions(rest, verb: "new"))
    case "attach", "a": return try .attach(parseCreateOptions(rest, verb: "attach"))
    case "history", "hi": return try parseHistory(rest)
    case "send", "s":
      guard let name = rest.first else { throw UsageError(message: "send requires <name>.") }
      return .send(name: name, textArgs: Array(rest.dropFirst()))
    case "print", "p":
      guard let name = rest.first else { throw UsageError(message: "print requires <name>.") }
      return .displayPrint(name: name, textArgs: Array(rest.dropFirst()))
    case "run", "r": return try parseRun(rest)
    case "wait", "w", "tail", "t", "write", "wr", "detach", "d", "kill", "k":
      return try parseStreamAndControlCommand(verb: verb, rest: rest)
    default: return nil
    }
  }

  private static func parseStreamAndControlCommand(verb: String, rest: [String]) throws -> ParsedCommand? {
    switch verb {
    case "wait", "w":
      guard !rest.isEmpty else { throw UsageError(message: "wait requires at least one <name>.") }
      return .wait(names: rest)
    case "tail", "t":
      guard !rest.isEmpty else { throw UsageError(message: "tail requires at least one <name>.") }
      return .tail(names: rest)
    case "write", "wr":
      guard rest.count == 2 else { throw UsageError(message: "write requires <name> <file_path>.") }
      return .write(name: rest[0], filePath: rest[1])
    case "detach", "d":
      guard rest.count == 1 else { throw UsageError(message: "detach requires <name>.") }
      return .detach(name: rest[0])
    case "kill", "k":
      return try parseKill(rest)
    default: return nil
    }
  }

  private static func parseList(_ args: [String]) throws -> ParsedCommand {
    var short = false
    var json = false
    for arg in args {
      switch arg {
      case "--short": short = true
      case "--json": json = true
      default: throw UsageError(message: "unknown option for ls: '\(arg)'.")
      }
    }
    guard !(short && json) else { throw UsageError(message: "ls cannot combine --short and --json.") }
    return .list(short: short, json: json)
  }

  private struct CreateAccumulator {
    var name: String?
    var cwd: String?
    var shell: String?
    var labels: [(key: String, value: String)] = []
    var command: [String] = []
  }

  private static func parseCreateOptions(_ args: [String], verb: String) throws -> RostaCreate.Options {
    var state = CreateAccumulator()
    var i = 0
    while i < args.count {
      let arg = args[i]
      if arg == "--" {
        state.command = Array(args[(i + 1)...])
        break
      }
      if state.name != nil, !arg.hasPrefix("-") {
        state.command = Array(args[i...])
        break
      }
      if let step = try consumeCreateOption(args, index: i, state: &state) {
        i += step
        continue
      }
      guard !arg.hasPrefix("-") else { throw UsageError(message: "unknown option for \(verb): '\(arg)'.") }
      state.name = arg
      i += 1
    }
    guard let resolvedName = state.name else { throw UsageError(message: "\(verb) requires <name>.") }
    return RostaCreate.Options(
      name: resolvedName, cwd: state.cwd, labels: state.labels, shell: state.shell, command: state.command
    )
  }

  private static func consumeCreateOption(_ args: [String], index: Int, state: inout CreateAccumulator) throws -> Int? {
    let arg = args[index]
    if let (value, consumed) = try readOptionValue("--cwd", in: args, at: index) {
      state.cwd = value
      return consumed
    }
    if let (value, consumed) = try readOptionValue("--shell", in: args, at: index) {
      state.shell = value
      return consumed
    }
    if let (value, consumed) = try readOptionValue("--labels", in: args, at: index) {
      try state.labels.append(contentsOf: RostaMetadata.parseLabelsFlag(value))
      return consumed
    }
    _ = arg
    return nil
  }

  private static func readOptionValue(_ flag: String, in args: [String], at index: Int) throws -> (String, Int)? {
    let arg = args[index]
    if arg == flag {
      guard index + 1 < args.count else { throw UsageError(message: "\(flag) requires a value.") }
      return (args[index + 1], 2)
    }
    if arg.hasPrefix(flag + "=") {
      return (String(arg.dropFirst(flag.count + 1)), 1)
    }
    return nil
  }

  private struct HistoryAccumulator {
    var name: String?
    var screenOnly = false
    var scrollback: Int?
    var format: RostaHistoryOptions.Format = .plain
    var sawFormat = false
  }

  private static func parseHistory(_ args: [String]) throws -> ParsedCommand {
    var state = HistoryAccumulator()
    var i = 0
    while i < args.count {
      if let step = try consumeHistoryFlag(args, at: i, state: &state) {
        i += step
        continue
      }
      let arg = args[i]
      guard !arg.hasPrefix("-") else { throw UsageError(message: "unknown option for history: '\(arg)'.") }
      guard state.name == nil else { throw UsageError(message: "unexpected extra argument for history: '\(arg)'.") }
      state.name = arg
      i += 1
    }
    guard let sessionName = state.name else { throw UsageError(message: "history requires <name>.") }
    let options = RostaHistoryOptions(
      screenOnly: state.screenOnly, scrollbackLines: state.scrollback, format: state.format
    )
    return .history(name: sessionName, options: options)
  }

  private static func consumeHistoryFlag(_ args: [String], at index: Int, state: inout HistoryAccumulator) throws
    -> Int?
  {
    switch args[index] {
    case "--screen":
      state.screenOnly = true
      return 1
    case "--vt":
      guard !state.sawFormat || state.format == .vt
      else { throw UsageError(message: "cannot combine --vt and --html.") }
      state.format = .vt
      state.sawFormat = true
      return 1
    case "--html":
      guard !state.sawFormat || state.format == .html else {
        throw UsageError(message: "cannot combine --vt and --html.")
      }
      state.format = .html
      state.sawFormat = true
      return 1
    default:
      if let (raw, consumed) = try readOptionValue("--scrollback", in: args, at: index) {
        guard let n = Int(raw), n >= 0 else {
          throw UsageError(message: "--scrollback requires a non-negative integer.")
        }
        state.scrollback = n
        return consumed
      }
      return nil
    }
  }

  private static func parseRun(_ args: [String]) throws -> ParsedCommand {
    var name: String?
    var detach = false
    var forceStdin = false
    var command: [String] = []
    var i = 0
    while i < args.count {
      let arg = args[i]
      if arg == "--" {
        command = Array(args[(i + 1)...])
        break
      }
      if command.isEmpty, arg == "-d" || arg == "--detach" {
        detach = true
      } else if command.isEmpty, arg == "--stdin" {
        forceStdin = true
      } else if name == nil {
        guard !arg.hasPrefix("-") else { throw UsageError(message: "unknown option for run: '\(arg)'.") }
        name = arg
      } else {
        command = Array(args[i...])
        break
      }
      i += 1
    }
    guard let sessionName = name, !command.isEmpty else {
      throw UsageError(message: "run requires <name> and <command...>.")
    }
    return .runCmd(name: sessionName, detach: detach, forceStdin: forceStdin, command: command)
  }

  private static func parseKill(_ args: [String]) throws -> ParsedCommand {
    var force = false
    var names: [String] = []
    for arg in args {
      if arg == "--force" || arg == "-f" {
        force = true
      } else if arg.hasPrefix("-") {
        throw UsageError(message: "unknown option for kill: '\(arg)'.")
      } else {
        names.append(arg)
      }
    }
    guard !names.isEmpty else { throw UsageError(message: "kill requires at least one <name>.") }
    return .kill(names: names, force: force)
  }

  private static func parseMetadataCommand(verb: String, rest: [String]) throws -> ParsedCommand? {
    switch verb {
    case "get":
      guard (1 ... 2).contains(rest.count) else { throw UsageError(message: "get requires <name> [key].") }
      return .getLabel(name: rest[0], key: rest.count == 2 ? rest[1] : nil)
    case "set":
      guard rest.count >= 2 else { throw UsageError(message: "set requires <name> k=v...") }
      return .setLabels(name: rest[0], assignments: Array(rest.dropFirst()))
    case "clear":
      guard rest.count == 1 else { throw UsageError(message: "clear requires <name>.") }
      return .clearLabels(name: rest[0])
    case "print-env":
      return try parsePrintEnv(rest)
    default:
      return nil
    }
  }

  private static func parsePrintEnv(_ rest: [String]) throws -> ParsedCommand {
    var shellQuote = false
    var positional: [String] = []
    for arg in rest {
      if arg == "-s" || arg == "--shell" {
        shellQuote = true
      } else if arg.hasPrefix("-") {
        throw UsageError(message: "unknown option for print-env: '\(arg)'.")
      } else {
        positional.append(arg)
      }
    }
    guard (1 ... 2).contains(positional.count) else {
      throw UsageError(message: "print-env requires [-s|--shell] <name> [key].")
    }
    return .printEnv(name: positional[0], key: positional.count == 2 ? positional[1] : nil, shellQuote: shellQuote)
  }
}
