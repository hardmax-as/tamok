#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif
import Foundation
import TamokProtocol

/// `tamok`, for agents and people on this Mac: list the sessions the phone sees, stream read-only session events,
/// attach a terminal, start a new session in a catalog folder with a brief, or open an opt-in SSH tunnel.
/// It is a link to tamok-host and talks only to the running host over its local socket, where each side checks
/// that the other is the same signed executable. Every start is this one command: the host checks the folder
/// against its catalog, passes the start through its gate and audits it.
public enum TamokCLI {
  static let usage = """
  usage: tamok ls [--json]
         tamok events [--json] [--once | --limit <N>]
         tamok targets <folder>
         tamok start <folder> --agent claude|codex|opencode [--branch <new-branch>]
                     [--parent <session-id>] [--brief <text> | --brief-file <path or ->] [--target <id>]
         tamok attach <session>
         tamok ssh-tunnel <user@host> [--local-port N] [--remote-port N]
                          [--bind 127.0.0.1] [--ssh-port N] [--identity PATH] [--print]
  The folder is a repository, worktree or folder in the host's catalog. --branch makes a new worktree from a
  repository's root. --parent links the new session under a live local session without writing to that parent.
  The brief is the new session's first prompt. Starts are audited as "local-cli".
  """

  enum Command: Equatable {
    case list(json: Bool)
    case events(json: Bool, limit: Int?)
    case targets(String)
    case start(LocalCommand.CLIStartRequest)
    case attach(String)
    case sshTunnel(SSHTunnelCommand)
  }

  struct ParseError: Error, Equatable {
    let message: String
  }

  public static func run(_ arguments: [String]) async -> Int32 {
    if arguments.isEmpty || arguments.contains("--help") || arguments.contains("-h") {
      print(usage)
      return arguments.isEmpty ? 64 : 0
    }
    do {
      let command = try parse(arguments, readBrief: readBrief)
      if case let .sshTunnel(tunnel) = command {
        return try await SSHTunnelRunner.run(tunnel)
      }
      return try await execute(command, client: Client(directory: HostConfig.defaultDataDirectory()))
    } catch let error as ParseError {
      TamokCommandLine.printError("tamok: \(error.message)\n\n\(usage)")
      return 64
    } catch let error as SSHTunnelError {
      TamokCommandLine.printError("tamok: \(error.localizedDescription)")
      return 1
    } catch let failure as LocalCommand.Failure {
      TamokCommandLine.printError("tamok: \(failure.message)")
      return 1
    } catch {
      TamokCommandLine.printError("tamok: tamok-host does not answer on this Mac. Start it, then try again.")
      return 69
    }
  }

  static func parse(_ arguments: [String], readBrief: (String) throws -> String) throws -> Command {
    guard let first = arguments.first else { throw ParseError(message: "missing command") }
    let rest = Array(arguments.dropFirst())
    switch first {
    case "ls": return try parseList(rest)
    case "events": return try parseEvents(rest)
    case "targets": return try .targets(folder(parseSingle(rest, label: "targets takes one folder")))
    case "attach": return try .attach(parseSingle(rest, label: "attach takes one session id"))
    case "start": return try .start(parseStart(rest, readBrief: readBrief))
    case "ssh-tunnel": return try parseSSHTunnel(rest)
    default: throw ParseError(message: "unknown command \(first)")
    }
  }

  private static func parseList(_ arguments: [String]) throws -> Command {
    guard arguments.allSatisfy({ $0 == "--json" }), arguments.count <= 1 else {
      throw ParseError(message: "ls takes --json")
    }
    return .list(json: arguments.count == 1)
  }

  private static func parseSingle(_ arguments: [String], label: String) throws -> String {
    guard arguments.count == 1 else { throw ParseError(message: label) }
    return arguments[0]
  }

  private static func parseSSHTunnel(_ arguments: [String]) throws -> Command {
    do {
      return try .sshTunnel(SSHTunnelRunner.parse(arguments))
    } catch let error as SSHTunnelError {
      throw ParseError(message: error.localizedDescription)
    }
  }

  private static func parseEvents(_ arguments: [String]) throws -> Command {
    var rest = arguments[...]
    var json = false
    var once = false
    var limit: Int?
    while let option = rest.popFirst() {
      switch option {
      case "--json":
        guard !json else { throw ParseError(message: "give --json once") }
        json = true
      case "--once":
        guard !once, limit == nil else { throw ParseError(message: "use either --once or --limit") }
        once = true
      case "--limit":
        guard !once, limit == nil else { throw ParseError(message: "use either --once or --limit") }
        guard let value = rest.popFirst(), let count = Int(value), count > 0 else {
          throw ParseError(message: "--limit needs a positive integer")
        }
        limit = count
      default:
        throw ParseError(message: "unknown option \(option)")
      }
    }
    return .events(json: json, limit: once ? 1 : limit)
  }

  private static func parseStart(_ arguments: [String], readBrief: (String) throws -> String) throws
    -> LocalCommand.CLIStartRequest
  {
    var rest = arguments[...]
    guard let path = rest.popFirst(), !path.hasPrefix("-") else { throw ParseError(message: "start needs a folder") }
    var flags = StartFlags()
    while let option = rest.popFirst() {
      guard let value = rest.popFirst() else { throw ParseError(message: "\(option) needs a value") }
      try flags.set(option, value, readBrief: readBrief)
    }
    guard let agent = flags.agent else { throw ParseError(message: "start needs --agent claude, codex or opencode") }
    return LocalCommand.CLIStartRequest(
      requestId: "cli-" + UUID().uuidString.lowercased(), path: folder(path), newBranch: flags.branch, agent: agent,
      brief: flags.brief ?? "", target: flags.target, parentSessionId: flags.parentSessionId
    )
  }

  private struct StartFlags {
    var agent: StartAgent?
    var branch: String?
    var brief: String?
    var target: String?
    var parentSessionId: String?

    mutating func set(_ option: String, _ value: String, readBrief: (String) throws -> String) throws {
      switch option {
      case "--agent":
        guard let known = StartAgent(rawValue: value) else { throw ParseError(message: "unknown agent \(value)") }
        agent = known
      case "--branch": branch = value
      case "--target": target = value
      case "--parent":
        guard parentSessionId == nil else { throw ParseError(message: "give --parent once") }
        guard let valid = ParentSessionID.validate(value) else {
          throw ParseError(message: "--parent must be 1-\(ParentSessionID.maxBytes) printable non-whitespace bytes")
        }
        parentSessionId = valid
      case "--brief", "--brief-file":
        guard brief == nil else { throw ParseError(message: "give the brief once") }
        brief = option == "--brief" ? value : try readBrief(value)
      default: throw ParseError(message: "unknown option \(option)")
      }
    }
  }

  /// An absolute, standardized path; a relative one is taken from the current directory.
  static func folder(_ path: String) -> String {
    let base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    return URL(fileURLWithPath: path, relativeTo: base).standardizedFileURL.path
  }

  /// A brief file of at most 64 KiB, or standard input for "-".
  static func readBrief(_ path: String) throws -> String {
    let handle = path == "-" ? FileHandle.standardInput : try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
    let data = try handle.read(upToCount: 64 * 1024 + 1) ?? Data()
    guard data.count <= 64 * 1024, let text = String(data: data, encoding: .utf8) else {
      throw ParseError(message: "the brief must be UTF-8 text of at most 64 KiB")
    }
    return text
  }
}
