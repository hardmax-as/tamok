#if canImport(CryptoKit)
  import CryptoKit
#else
  import Crypto
#endif
import Foundation

/// A dry run of one hooks file: whether it exists, whether the action changes it, which events gain or lose
/// a Tamok handler, and the file's fingerprint when planned.
struct HookFilePlan: Equatable, Sendable {
  var existed: Bool
  var changes: Bool
  var added: [String]
  var removed: [String]
  var fingerprint: String
}

/// What an install or uninstall did to a hooks file.
public enum HookInstallOutcome: Equatable, Sendable {
  case unchanged
  /// The file was rewritten. `backupPath` is nil when the file did not exist before.
  case written(backupPath: String?)
}

public enum HookInstallError: Error, Equatable, Sendable {
  case unreadable(String)
  case notAnObject
  case tooLarge
}

/// Adds and removes Tamok's hook handlers in a Claude Code `settings.json` or Codex `hooks.json`
/// (both use `{"hooks": {Event: [{"matcher"?, "hooks": [handler, …]}]}}`). Additive and
/// removable (docs/CLAUDE.md, non-negotiable 2):
/// - Tamok's handlers are recognised by `isTamokHandler` (URL or command), everything else is kept
///   as it was, in order, with the original text of every string and number.
/// - Install is idempotent: when the file already holds exactly the desired handlers, it is not touched.
/// - Each install appends its own matcher group per event, so uninstall restores the original bytes.
/// - Writes are atomic (temp file + rename, symlinks resolved, permissions kept) after a timestamped backup.
struct HookFileEditor {
  var path: String
  var desired: [(event: String, handler: OrderedJSON)]
  var isTamokHandler: (OrderedJSON) -> Bool

  func install(now: Date) throws -> HookInstallOutcome {
    let (document, existed) = try load()
    if isExactlyInstalled(document) {
      return .unchanged
    }
    var updated = strip(document)
    var hooks = updated["hooks"] ?? .object([])
    for (event, handler) in desired {
      let group = OrderedJSON.fields([("hooks", .array([handler]))])
      hooks.set(event, .array((hooks[event]?.elements ?? []) + [group]))
    }
    updated.set("hooks", hooks)
    return try write(updated, existed: existed, now: now)
  }

  func uninstall(now: Date) throws -> HookInstallOutcome {
    let (document, existed) = try load()
    guard existed else { return .unchanged }
    let updated = strip(document)
    if updated == document {
      return .unchanged
    }
    return try write(updated, existed: true, now: now)
  }

  func installedEvents() throws -> [String] {
    let (document, _) = try load()
    return (document["hooks"]?.members ?? []).compactMap { member in
      handlers(in: member.value).contains(where: isTamokHandler) ? member.key : nil
    }
  }

  /// What `install` (or `uninstall`) would do, without writing anything (TAM-50: shown on the phone before
  /// the second tap). `fingerprint` changes whenever the file's bytes change, so a plan made from an older
  /// file is refused.
  func plan(install: Bool) throws -> HookFilePlan {
    let (document, existed) = try load()
    let fingerprint = Self.fingerprint(path)
    let installed = Dictionary(
      (document["hooks"]?.members ?? []).map { ($0.key, handlers(in: $0.value).filter(isTamokHandler)) },
      uniquingKeysWith: { first, second in first + second }
    ).filter { !$0.value.isEmpty }
    if install {
      if isExactlyInstalled(document) {
        return HookFilePlan(existed: existed, changes: false, added: [], removed: [], fingerprint: fingerprint)
      }
      let wanted = Dictionary(desired.map { ($0.event, $0.handler) }) { first, _ in first }
      let added = desired.map(\.event).filter { event in installed[event] != wanted[event].map { [$0] } }
      let removed = installed.keys.filter { wanted[$0] == nil }.sorted()
      return HookFilePlan(existed: existed, changes: true, added: added, removed: removed, fingerprint: fingerprint)
    }
    let removed = (document["hooks"]?.members ?? []).map(\.key).filter { installed[$0] != nil }
    return HookFilePlan(
      existed: existed, changes: existed && !removed.isEmpty, added: [], removed: removed, fingerprint: fingerprint
    )
  }

  /// SHA-256 of the file's bytes, or "absent".
  static func fingerprint(_ path: String) -> String {
    let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
    guard let data = FileManager.default.contents(atPath: url.path) else { return "absent" }
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  // MARK: Document

  private func load() throws -> (OrderedJSON, Bool) {
    let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
    guard FileManager.default.fileExists(atPath: url.path) else { return (.object([]), false) }
    guard let stat = BoundedFile.stat(url.path), stat.size <= 4 * 1024 * 1024 else { throw HookInstallError.tooLarge }
    guard let data = FileManager.default.contents(atPath: url.path) else {
      throw HookInstallError.unreadable((path as NSString).lastPathComponent)
    }
    let document: OrderedJSON
    do {
      document = try OrderedJSON.parse(data)
    } catch {
      throw HookInstallError.unreadable((path as NSString).lastPathComponent)
    }
    guard document.members != nil else { throw HookInstallError.notAnObject }
    return (document, true)
  }

  private func handlers(in eventValue: OrderedJSON) -> [OrderedJSON] {
    (eventValue.elements ?? []).flatMap { $0["hooks"]?.elements ?? [] }
  }

  private func isExactlyInstalled(_ document: OrderedJSON) -> Bool {
    let hooks = document["hooks"]?.members ?? []
    let wanted = Dictionary(desired.map { ($0.event, $0.handler) }) { first, _ in first }
    for member in hooks {
      let ours = handlers(in: member.value).filter(isTamokHandler)
      if let handler = wanted[member.key] {
        guard ours == [handler] else { return false }
      } else if !ours.isEmpty {
        return false
      }
    }
    return wanted.keys.allSatisfy { key in hooks.contains { $0.key == key } }
  }

  /// Removes Tamok's handlers; groups, events and the `hooks` key that become empty because of it go too.
  private func strip(_ document: OrderedJSON) -> OrderedJSON {
    guard let hookMembers = document["hooks"]?.members else { return document }
    var keptMembers: [OrderedJSON.Member] = []
    for member in hookMembers {
      guard let groups = member.value.elements else {
        keptMembers.append(member)
        continue
      }
      var keptGroups: [OrderedJSON] = []
      for group in groups {
        guard let handlers = group["hooks"]?.elements, handlers.contains(where: isTamokHandler) else {
          keptGroups.append(group)
          continue
        }
        let remaining = handlers.filter { !isTamokHandler($0) }
        if remaining.isEmpty {
          continue
        }
        var trimmed = group
        trimmed.set("hooks", .array(remaining))
        keptGroups.append(trimmed)
      }
      if keptGroups.isEmpty, !groups.isEmpty {
        continue
      }
      keptMembers.append(OrderedJSON.Member(key: member.key, rawKey: member.rawKey, value: .array(keptGroups)))
    }
    var result = document
    if keptMembers.isEmpty, !hookMembers.isEmpty {
      result.remove("hooks")
    } else {
      result.set("hooks", .object(keptMembers))
    }
    return result
  }

  // MARK: Write

  private func write(_ document: OrderedJSON, existed: Bool, now: Date) throws -> HookInstallOutcome {
    let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
    let manager = FileManager.default
    var backup: String?
    var permissions: NSNumber?
    if existed {
      let formatter = DateFormatter()
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.dateFormat = "yyyyMMdd-HHmmss"
      let backupPath = url.path + ".tamok-backup-" + formatter.string(from: now)
      if !manager.fileExists(atPath: backupPath) {
        try manager.copyItem(atPath: url.path, toPath: backupPath)
      }
      backup = backupPath
      permissions = (try? manager.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber
    }
    let temp = url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).tamok-\(UUID().uuidString)")
    let data = Data((document.serialized() + "\n").utf8)
    guard manager.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: permissions ?? 0o644])
    else { throw HookInstallError.unreadable(temp.lastPathComponent) }
    guard rename(temp.path, url.path) == 0 else {
      try? manager.removeItem(at: temp)
      throw HookInstallError.unreadable(url.lastPathComponent)
    }
    return .written(backupPath: backup)
  }
}

/// Tamok's command hooks in a Claude Code `settings.json`
/// The installer also recognises legacy Tamok HTTP entries for migration and uninstall.
/// Never run against the real `~/.claude/settings.json` from tests.
public struct ClaudeHookInstaller: Sendable {
  public static let eventHooks = [
    "Notification", "Stop", "StopFailure", "PreToolUse", "PostToolUse", "PermissionDenied", "SessionStart",
    "SessionEnd", "MessageDisplay", "UserPromptSubmit", "SubagentStart", "SubagentStop",
  ]
  /// Seconds Claude Code waits on `MessageDisplay` (TAM-44). It holds each batch of reply text until the hook
  /// returns; the host answers at once, and a host that is down costs at most this before the text shows.
  public static let messageDisplayTimeout = 2
  /// Environment variables passed as headers so the host can tie a hook to its terminal.
  public static let headerVariables = [
    ("X-Tamok-Zmx-Session", "ZMX_SESSION"),
    ("X-Tamok-Herdr-Pane", "HERDR_PANE_ID"),
    ("X-Tamok-Tmux-Pane", "TMUX_PANE"),
  ]

  public var settingsPath: String
  public var executablePath: String
  public var socketPath: String
  public var permissionTimeout: Int
  public var eventTimeout: Int

  public init(
    settingsPath: String,
    executablePath: String,
    socketPath: String,
    permissionTimeout: Int = 560,
    eventTimeout: Int = 5
  ) {
    self.settingsPath = settingsPath
    self.executablePath = executablePath
    self.socketPath = socketPath
    self.permissionTimeout = permissionTimeout
    self.eventTimeout = eventTimeout
  }

  public static func isTamokURL(_ url: String) -> Bool {
    url.wholeMatch(of: /http:\/\/127\.0\.0\.1:\d{1,5}\/hooks\/claude\/(permission-request|event)/) != nil
  }

  var editor: HookFileEditor {
    let desired = (["PermissionRequest"] + Self.eventHooks).map { event in
      let timeout = switch event {
      case "PermissionRequest": permissionTimeout
      case "MessageDisplay": Self.messageDisplayTimeout
      default: eventTimeout
      }
      let handler = HookForwarder.handler(
        agent: .claude,
        event: event,
        executable: executablePath,
        socket: socketPath,
        timeout: timeout
      )
      return (event: event, handler: handler)
    }
    return HookFileEditor(path: settingsPath, desired: desired) { handler in
      (handler["type"]?.stringValue == "http" && Self.isTamokURL(handler["url"]?.stringValue ?? ""))
        || (handler["type"]?.stringValue == "command" && HookForwarder.isInstalledCommand(
          handler["command"]?.stringValue ?? "",
          agent: .claude,
          executablePath: executablePath
        ))
    }
  }

  @discardableResult
  public func install(now: Date = Date()) throws -> HookInstallOutcome {
    try editor.install(now: now)
  }

  @discardableResult
  public func uninstall(now: Date = Date()) throws -> HookInstallOutcome {
    try editor.uninstall(now: now)
  }

  public func installedEvents() throws -> [String] {
    try editor.installedEvents()
  }

  func plan(install: Bool) throws -> HookFilePlan {
    try editor.plan(install: install)
  }
}

/// Tamok's command hooks in a Codex `hooks.json` (Codex supports only `command` and `mcp_tool`
/// handlers). Each calls `tamok-host hook codex <event>`, which forwards stdin to the host.
/// Codex must trust non-managed hooks once in `/hooks` before they run.
public struct CodexHookInstaller: Sendable {
  public static let events = [
    "SessionStart", "UserPromptSubmit", "PreToolUse", "PermissionRequest", "PostToolUse", "Stop",
  ]

  public var hooksPath: String
  public var executablePath: String
  public var socketPath: String
  public var permissionTimeout: Int
  public var eventTimeout: Int

  public init(
    hooksPath: String, executablePath: String, socketPath: String, permissionTimeout: Int = 560, eventTimeout: Int = 5
  ) {
    self.hooksPath = hooksPath
    self.executablePath = executablePath
    self.socketPath = socketPath
    self.permissionTimeout = permissionTimeout
    self.eventTimeout = eventTimeout
  }

  public static func isTamokCommand(_ command: String) -> Bool {
    HookForwarder.isInstalledCommand(command, agent: .codex)
  }

  /// Single-quoted for `sh -c`.
  static func shellQuote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }

  var editor: HookFileEditor {
    let desired = Self.events.map { event -> (event: String, handler: OrderedJSON) in
      let timeout = event == "PermissionRequest" ? permissionTimeout : eventTimeout
      let handler = HookForwarder.handler(
        agent: .codex,
        event: event,
        executable: executablePath,
        socket: socketPath,
        timeout: timeout
      )
      return (event, handler)
    }
    return HookFileEditor(path: hooksPath, desired: desired) { handler in
      handler["type"]?.stringValue == "command" && HookForwarder.isInstalledCommand(
        handler["command"]?.stringValue ?? "",
        agent: .codex,
        executablePath: executablePath
      )
    }
  }

  @discardableResult
  public func install(now: Date = Date()) throws -> HookInstallOutcome {
    try editor.install(now: now)
  }

  @discardableResult
  public func uninstall(now: Date = Date()) throws -> HookInstallOutcome {
    try editor.uninstall(now: now)
  }

  public func installedEvents() throws -> [String] {
    try editor.installedEvents()
  }

  func plan(install: Bool) throws -> HookFilePlan {
    try editor.plan(install: install)
  }
}
