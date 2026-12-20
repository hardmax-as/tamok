import Foundation
import TamokProtocol

/// Errors thrown by `RexCLI` when untrusted Rex CLI output breaks its expected contract.
public enum RexCLIError: Error, Equatable, Sendable {
  case malformedListing
  case missingRequiredField(String)
  case invalidIdentifier(String)
}

/// Structured OSC 7501 program status reported by Rex for a terminal block.
public struct RexProgramStatus: Equatable, Sendable {
  public var state: String
  public var kind: String?
  public var app: String?
  public var title: String?
  public var message: String?

  public init(state: String, kind: String? = nil, app: String? = nil, title: String? = nil, message: String? = nil) {
    self.state = state
    self.kind = kind
    self.app = app
    self.title = title
    self.message = message
  }
}

/// One terminal block from `rex ls --json`.
public struct RexPane: Equatable, Sendable {
  public var blockId: String
  public var sessionName: String?
  public var title: String?
  public var cwd: String?
  public var pid: Int32?
  public var tty: String?
  public var columns: Int?
  public var rows: Int?
  public var programStatus: RexProgramStatus?

  public init(
    blockId: String,
    sessionName: String? = nil,
    title: String? = nil,
    cwd: String? = nil,
    pid: Int32? = nil,
    tty: String? = nil,
    columns: Int? = nil,
    rows: Int? = nil,
    programStatus: RexProgramStatus? = nil
  ) {
    self.blockId = blockId
    self.sessionName = sessionName
    self.title = title
    self.cwd = cwd
    self.pid = pid
    self.tty = tty
    self.columns = columns
    self.rows = rows
    self.programStatus = programStatus
  }
}

/// Superlogical Rex CLI contract (`rex --autostart=false block ls --all --json`, `capture --format=vt`, `send`,
/// `send-key`). All invocations are argv-only with strict timeouts (`<= 3s`), bounded output (`<= 512 KiB`), and
/// validated block IDs.
public enum RexCLI {
  public static let maxOutputBytes = 512 * 1024
  public static let commandTimeout: Duration = .seconds(3)
  public static let maxIdentifierBytes = 128
  private static let allowedTerminalTypes: Set<String> = ["terminal", "com.superlogical.terminal"]

  /// Locates an installed `rex` executable without launching or probing any server.
  public static func findExecutable(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    directories: [String] = ExecutableLocator.defaultDirectories()
  ) -> String? {
    let pathDirs = (environment["PATH"] ?? "")
      .split(separator: ":")
      .map(String.init)
      .filter { !$0.isEmpty }
    let searchDirs = pathDirs + directories + [
      "/Applications/Rex.app/Contents/Resources/bin",
      "/Applications/Rex.app/Contents/MacOS",
    ]
    return ExecutableLocator.find("rex", in: searchDirs)
  }

  /// Strict block/session identifier validation: non-empty, bounded, ASCII safe, never starting with `-`.
  public static func isValidIdentifier(_ text: String) -> Bool {
    guard !text.isEmpty, text.utf8.count <= maxIdentifierBytes, !text.hasPrefix("-") else { return false }
    return text.utf8.allSatisfy { byte in
      (byte >= 0x30 && byte <= 0x39) // 0-9
        || (byte >= 0x41 && byte <= 0x5A) // A-Z
        || (byte >= 0x61 && byte <= 0x7A) // a-z
        || byte == 0x2D || byte == 0x5F || byte == 0x2E || byte == 0x3A // - _ . :
    }
  }

  /// Parses `rex ls --json` output. Fails loudly on malformed JSON or terminal entries missing a valid identifier.
  public static func parseList(_ data: Data) throws -> [RexPane] {
    guard data.count <= maxOutputBytes,
          let json = try? JSONSerialization.jsonObject(with: data)
    else {
      throw RexCLIError.malformedListing
    }
    let items: [[String: Any]]
    if let array = json as? [[String: Any]] {
      items = array
    } else if let object = json as? [String: Any],
              let nested = (object["blocks"] ?? object["panes"] ?? object["sessions"]) as? [[String: Any]]
    {
      items = nested
    } else {
      throw RexCLIError.malformedListing
    }

    var panes: [RexPane] = []
    for item in DiscoveryCoverage.bounded(items, to: 1000) {
      if let blockType = (item["type"] ?? item["kind"]) as? String,
         !allowedTerminalTypes.contains(blockType.lowercased())
      {
        continue
      }
      try panes.append(parsePane(item))
    }
    return panes
  }

  private static func parsePane(_ item: [String: Any]) throws -> RexPane {
    guard let rawId = (item["block_id"] ?? item["id"]) as? String else {
      throw RexCLIError.missingRequiredField("id")
    }
    guard isValidIdentifier(rawId) else {
      throw RexCLIError.invalidIdentifier(rawId)
    }
    let size = item["size"] as? [String: Any]
    let rawCols = (item["cols"] ?? item["columns"] ?? size?["cols"] ?? size?["columns"]) as? Int
    let rawRows = (item["rows"] ?? size?["rows"]) as? Int
    let pidValue = (item["pid"] ?? item["shell_pid"]) as? Int
    let pid = pidValue.flatMap { $0 > 1 && $0 <= Int(Int32.max) ? Int32($0) : nil }
    let statusObj = (item["program_status"] ?? item["programStatus"]) as? [String: Any]
    return RexPane(
      blockId: rawId,
      sessionName: cleanText(item["session"] as? String ?? item["session_name"] as? String),
      title: cleanText(item["title"] as? String),
      cwd: parseCwd(item["cwd"] as? String),
      pid: pid,
      tty: TerminalRoots.ttyName((item["tty"] ?? item["tty_name"]) as? String),
      columns: rawCols.flatMap { (1 ... 1000).contains($0) ? $0 : nil },
      rows: rawRows.flatMap { (1 ... 500).contains($0) ? $0 : nil },
      programStatus: statusObj.flatMap(parseProgramStatus)
    )
  }

  private static func parseProgramStatus(_ object: [String: Any]) -> RexProgramStatus? {
    guard let rawState = object["state"] as? String else { return nil }
    let state = rawState.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard let parsed = ProgramStatusReport.State(rawValue: state), parsed != .clear else { return nil }
    return RexProgramStatus(
      state: state,
      kind: (object["kind"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
      app: cleanText(object["app"] as? String, limit: ProgramStatusReport.maxAppBytes),
      title: cleanText(object["title"] as? String, limit: ProgramStatusReport.maxTitleDecoded),
      message: cleanText((object["msg"] ?? object["message"]) as? String, limit: ProgramStatusReport.maxMsgDecoded)
    )
  }

  /// Maps a Rex-reported OSC 7501 status object into Tamok's `ProgramStatusSummary`.
  public static func programStatusSummary(
    from status: RexProgramStatus,
    changedAt: Date
  ) -> ProgramStatusSummary? {
    guard let state = ProgramStatusReport.State(rawValue: status.state) else { return nil }
    let kind = state == .blocked ? status.kind.flatMap(ProgramStatusReport.Kind.init(rawValue:)) : nil
    let text = status.message ?? status.title
    return ProgramStatusSummary(
      state: state.sessionState(kind: kind),
      activity: text.map(ActivityLine.cap),
      app: status.app,
      changedAt: changedAt
    )
  }

  private static func cleanText(_ value: String?, limit: Int = WireLimits.maxPreviewCharacters) -> String? {
    guard let value else { return nil }
    let cleaned = value.oneLine(limit: limit)
    return cleaned.isEmpty ? nil : cleaned
  }

  private static func parseCwd(_ value: String?) -> String? {
    guard let value, !value.isEmpty, value.utf8.count <= 4096, !value.utf8.contains(0) else { return nil }
    if value.hasPrefix("file://") {
      return WezTermParsers.path(fromFileURL: value)
    }
    return value.hasPrefix("/") ? value : nil
  }

  // MARK: - Command Builders (argv-only, bounded timeouts & output)

  /// Lists all Rex terminal blocks without autostarting a stopped `rex-server`.
  public static func listRequest(executable: String) -> CommandRequest {
    CommandRequest(
      executable, ["--autostart=false", "block", "ls", "--all", "--json"],
      timeout: commandTimeout, maxOutputBytes: maxOutputBytes
    )
  }

  public static func captureRequest(
    executable: String,
    blockId: String,
    escapes: Bool
  ) throws -> CommandRequest {
    guard isValidIdentifier(blockId) else { throw RexCLIError.invalidIdentifier(blockId) }
    var args = ["--autostart=false", "capture", "--block", blockId]
    if escapes {
      args.append("--format=vt")
    }
    return CommandRequest(
      executable, args, timeout: commandTimeout, maxOutputBytes: min(WireLimits.maxScreenBytes, maxOutputBytes)
    )
  }

  /// Sends UTF-8 bytes via stdin (`rex send` reads stdin automatically when positional `TEXT` is omitted).
  public static func sendTextRequest(
    executable: String,
    blockId: String,
    payload: Data,
    submit: Bool = false
  ) throws -> CommandRequest {
    guard isValidIdentifier(blockId) else { throw RexCLIError.invalidIdentifier(blockId) }
    var args = ["--autostart=false", "send", "--block", blockId]
    if submit {
      args.append("--submit")
    }
    return CommandRequest(
      executable, args,
      stdin: payload, timeout: commandTimeout, maxOutputBytes: 64 * 1024
    )
  }

  public static func sendKeyRequest(
    executable: String,
    blockId: String,
    key: TerminalKey
  ) throws -> CommandRequest {
    guard isValidIdentifier(blockId) else { throw RexCLIError.invalidIdentifier(blockId) }
    return CommandRequest(
      executable, ["--autostart=false", "send-key", "--block", blockId, "--", keyName(key)],
      timeout: commandTimeout, maxOutputBytes: 64 * 1024
    )
  }

  // Exhaustive key-name mapping for `rex send-key`; a new `TerminalKey` cannot ship without a mapping.
  // swiftlint:disable:next cyclomatic_complexity
  public static func keyName(_ key: TerminalKey) -> String {
    switch key {
    case .enter: "Enter"
    case .escape: "Escape"
    case .tab: "Tab"
    case .shiftTab: "Shift+Tab"
    case .up: "Up"
    case .down: "Down"
    case .left: "Left"
    case .right: "Right"
    case .backspace: "Backspace"
    case .ctrlC: "Ctrl+c"
    case .one, .two, .three, .four, .five, .six, .seven, .eight, .nine, .yes, .no: key.rawValue
    case .ctrlA, .ctrlB, .ctrlD, .ctrlE, .ctrlF, .ctrlG, .ctrlH, .ctrlI, .ctrlJ, .ctrlK, .ctrlL, .ctrlM, .ctrlN,
         .ctrlO, .ctrlP, .ctrlQ, .ctrlR, .ctrlS, .ctrlT, .ctrlU, .ctrlV, .ctrlW, .ctrlX, .ctrlY, .ctrlZ:
      "Ctrl+" + String(key.controlLetter ?? "c")
    }
  }
}
