import Foundation

/// Validation errors for `SSHTunnelSpec` (TAM-254).
public enum SSHTunnelError: Error, Equatable, LocalizedError, Sendable {
  case invalidDestination(String)
  case invalidPort(String, Int)
  case nonLoopbackBind(String)
  case invalidIdentityFile(String)
  case missingValue(String)
  case unknownOption(String)
  case sshUnavailable

  public var errorDescription: String? {
    switch self {
    case let .invalidDestination(value):
      "Invalid SSH destination \(value). Use <host> or <user@host> without spaces, control or shell characters."
    case let .invalidPort(name, value):
      "Invalid \(name) \(value). Ports must be between 1 and 65535."
    case let .nonLoopbackBind(address):
      "Refusing non-loopback local bind \(address). Only 127.0.0.1 is allowed."
    case let .invalidIdentityFile(path):
      "Invalid identity file path \(path)."
    case let .missingValue(option):
      "\(option) needs a value."
    case let .unknownOption(option):
      "Unknown ssh-tunnel option \(option)."
    case .sshUnavailable:
      "ssh executable not found at /usr/bin/ssh or on PATH."
    }
  }
}

/// Validated, hardened specification for an opt-in SSH local port-forward tunnel to a remote `tamok-host` (TAM-254).
/// Always binds loopback `127.0.0.1` locally and forwards to `127.0.0.1:<remotePort>` on the remote host, so the
/// remote host's loopback check, pairing token, and identity allow-list stay intact.
public struct SSHTunnelSpec: Equatable, Hashable, Sendable {
  public static let loopbackBind = "127.0.0.1"
  public static let maxDestinationLength = 253
  public static let maxIdentityPathLength = 512

  public let destination: String
  public let localPort: Int
  public let remotePort: Int
  public let bindAddress: String
  public let sshPort: Int?
  public let identityFile: String?

  public init(
    destination: String,
    localPort: Int = HostConfig.defaultPort,
    remotePort: Int = HostConfig.defaultPort,
    bindAddress: String = Self.loopbackBind,
    sshPort: Int? = nil,
    identityFile: String? = nil
  ) throws {
    guard Self.isValidDestination(destination) else {
      throw SSHTunnelError.invalidDestination(destination)
    }
    guard (1 ... 65535).contains(localPort) else {
      throw SSHTunnelError.invalidPort("local port", localPort)
    }
    guard (1 ... 65535).contains(remotePort) else {
      throw SSHTunnelError.invalidPort("remote port", remotePort)
    }
    guard bindAddress == Self.loopbackBind else {
      throw SSHTunnelError.nonLoopbackBind(bindAddress)
    }
    if let sshPort {
      guard (1 ... 65535).contains(sshPort) else {
        throw SSHTunnelError.invalidPort("SSH port", sshPort)
      }
    }
    if let identityFile {
      guard Self.isValidIdentityFile(identityFile) else {
        throw SSHTunnelError.invalidIdentityFile(identityFile)
      }
    }
    self.destination = destination
    self.localPort = localPort
    self.remotePort = remotePort
    self.bindAddress = bindAddress
    self.sshPort = sshPort
    self.identityFile = identityFile
  }

  /// Hardened argv for `/usr/bin/ssh` (executed directly without a shell).
  public var arguments: [String] {
    var args = [
      "-N",
      "-T",
      "-o", "ExitOnForwardFailure=yes",
      "-o", "ServerAliveInterval=30",
      "-o", "ServerAliveCountMax=3",
      "-o", "ClearAllForwardings=yes",
      "-o", "ForwardAgent=no",
      "-o", "ForwardX11=no",
      "-L", "\(bindAddress):\(localPort):127.0.0.1:\(remotePort)",
    ]
    if let sshPort {
      args += ["-p", String(sshPort)]
    }
    if let identityFile {
      args += ["-i", identityFile]
    }
    args += ["--", destination]
    return args
  }

  /// Dry-run shell-safe command preview (`--print`). Every token is validated to contain no spaces or metacharacters.
  public var commandLine: String {
    (["ssh"] + arguments).joined(separator: " ")
  }

  /// Local loopback base URL reachable while the tunnel is open.
  public var localBaseURL: String {
    "http://\(bindAddress):\(localPort)"
  }

  private static let forbiddenShellScalars = Set("; &|$`(){}[]<>!?*~\"'\\#%^".unicodeScalars)

  static func containsForbiddenScalars(_ text: String) -> Bool {
    text.unicodeScalars.contains { scalar in
      scalar.value <= 0x20 || (0x7F ... 0x9F).contains(scalar.value) || forbiddenShellScalars.contains(scalar)
    }
  }

  static func isValidDestination(_ value: String) -> Bool {
    guard !value.isEmpty, value.count <= maxDestinationLength, !value.hasPrefix("-"),
          !containsForbiddenScalars(value)
    else { return false }
    let parts = value.split(separator: "@", omittingEmptySubsequences: false)
    guard parts.count == 1 || parts.count == 2 else { return false }
    if parts.count == 2 {
      let user = String(parts[0])
      let host = String(parts[1])
      return isValidUser(user) && isValidHost(host)
    }
    return isValidHost(String(parts[0]))
  }

  private static func isValidUser(_ user: String) -> Bool {
    guard !user.isEmpty, !user.hasPrefix("-") else { return false }
    return user.unicodeScalars.allSatisfy { scalar in
      (0x30 ... 0x39).contains(scalar.value) || (0x41 ... 0x5A).contains(scalar.value)
        || (0x61 ... 0x7A).contains(scalar.value) || scalar == "." || scalar == "_" || scalar == "-"
    }
  }

  private static func isValidHost(_ host: String) -> Bool {
    guard !host.isEmpty, !host.hasPrefix("-"), !host.hasPrefix("."), !host.hasSuffix("."), !host.contains("..") else {
      return false
    }
    return host.unicodeScalars.allSatisfy { scalar in
      (0x30 ... 0x39).contains(scalar.value) || (0x41 ... 0x5A).contains(scalar.value)
        || (0x61 ... 0x7A).contains(scalar.value) || scalar == "." || scalar == "-" || scalar == "_" || scalar == ":"
    }
  }

  static func isValidIdentityFile(_ path: String) -> Bool {
    guard !path.isEmpty, path.count <= maxIdentityPathLength, !path.hasPrefix("-"),
          !containsForbiddenScalars(path)
    else { return false }
    return true
  }
}

/// Parsed `ssh-tunnel` invocation.
public struct SSHTunnelCommand: Equatable, Sendable {
  public let spec: SSHTunnelSpec
  public let printOnly: Bool

  public init(spec: SSHTunnelSpec, printOnly: Bool) {
    self.spec = spec
    self.printOnly = printOnly
  }
}

/// Parses and optionally launches an explicit opt-in SSH tunnel (never automatic, never uses a shell).
public enum SSHTunnelRunner {
  public static let usage = """
  usage: tamok ssh-tunnel <user@host> [--local-port N] [--remote-port N]
                          [--bind 127.0.0.1] [--ssh-port N] [--identity PATH] [--print]
  """

  private struct ParseState {
    var destination: String?
    var localPort = HostConfig.defaultPort
    var remotePort = HostConfig.defaultPort
    var bindAddress = SSHTunnelSpec.loopbackBind
    var sshPort: Int?
    var identityFile: String?
    var printOnly = false

    mutating func consume(_ token: String, rest: inout ArraySlice<String>) throws {
      switch token {
      case "--print": printOnly = true
      case "--local-port": localPort = try SSHTunnelRunner.parsePort(option: token, value: rest.popFirst())
      case "--remote-port": remotePort = try SSHTunnelRunner.parsePort(option: token, value: rest.popFirst())
      case "--ssh-port": sshPort = try SSHTunnelRunner.parsePort(option: token, value: rest.popFirst())
      case "--bind": bindAddress = try requireValue(option: token, value: rest.popFirst())
      case "--identity": identityFile = try requireValue(option: token, value: rest.popFirst())
      default:
        guard !token.hasPrefix("-"), destination == nil else { throw SSHTunnelError.unknownOption(token) }
        destination = token
      }
    }

    private func requireValue(option: String, value: String?) throws -> String {
      guard let value else { throw SSHTunnelError.missingValue(option) }
      return value
    }
  }

  public static func parse(_ arguments: [String]) throws -> SSHTunnelCommand {
    var rest = arguments[...]
    var state = ParseState()
    while let token = rest.popFirst() {
      try state.consume(token, rest: &rest)
    }
    guard let destination = state.destination else {
      throw SSHTunnelError.invalidDestination("")
    }
    let spec = try SSHTunnelSpec(
      destination: destination,
      localPort: state.localPort,
      remotePort: state.remotePort,
      bindAddress: state.bindAddress,
      sshPort: state.sshPort,
      identityFile: state.identityFile
    )
    return SSHTunnelCommand(spec: spec, printOnly: state.printOnly)
  }

  public static func run(
    _ command: SSHTunnelCommand,
    output: (String) -> Void = { print($0) },
    locateSSH: (() -> String?)? = nil,
    launch: ((String, [String]) async throws -> Int32)? = nil
  ) async throws -> Int32 {
    if command.printOnly {
      output(command.spec.commandLine)
      return 0
    }
    let findSSH = locateSSH ?? {
      FileManager.default.isExecutableFile(atPath: "/usr/bin/ssh") ? "/usr/bin/ssh" : ExecutableLocator.find("ssh")
    }
    guard let executable = findSSH() else {
      throw SSHTunnelError.sshUnavailable
    }
    let execute = launch ?? runProcess
    return try await execute(executable, command.spec.arguments)
  }

  private static func parsePort(option: String, value: String?) throws -> Int {
    guard let value else { throw SSHTunnelError.missingValue(option) }
    guard let number = Int(value) else { throw SSHTunnelError.invalidPort(option, -1) }
    return number
  }

  /// ssh shares the terminal, and the tunnel lasts until ssh exits or the person stops it, so the wait has no deadline.
  private static func runProcess(_ executable: String, _ arguments: [String]) async throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    return try await ChildProcess.launch(process).exitStatus(timeout: nil)
  }
}
