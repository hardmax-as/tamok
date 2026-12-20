import CoreFoundation
import Foundation
import TamokClient
import TamokProtocol

/// One saved SupaCode terminal tab: its id, title and folder. SupaCode holds each tab in the zmx session
/// `supa-<content id in lowercase>`, which matches the tab id on unsplit tabs.
nonisolated struct SupaCodeTab: Equatable, Identifiable, Sendable {
  let id: UUID
  let title: String
  /// The tab's working directory, or its worktree's folder when it saved none.
  let folder: String
  /// The worktree (or plain folder) SupaCode files the tab under.
  let worktree: String

  var session: String {
    "supa-" + id.uuidString.lowercased()
  }

  /// The repository folder of a worktree under `~/.supacode/repos/<repository>/<worktree>`, else the worktree itself.
  /// Tabs group by this path, so two repositories with the same name stay apart.
  var groupPath: String {
    let parts = worktree.split(separator: "/", omittingEmptySubsequences: false)
    if let index = parts.lastIndex(of: "repos"), index > 0, parts[index - 1] == ".supacode", index + 2 < parts.count {
      return parts[...(index + 1)].joined(separator: "/")
    }
    return worktree
  }

  /// The group's name as plain text: folder names in SupaCode's layout are untrusted.
  var group: String {
    Self.plain(URL(filePath: groupPath, directoryHint: .isDirectory).lastPathComponent)
  }

  /// One line of plain text, without control or bidirectional formatting characters.
  static func plain(_ text: String) -> String {
    VTSanitizer.plainText(text).unicodeScalars
      .filter { !$0.properties.isBidiControl && !CharacterSet.controlCharacters.contains($0) }
      .reduce(into: "") { $0.unicodeScalars.append($1) }
  }

  /// An absolute path with `.` and `..` resolved, or nil.
  static func standardized(_ path: String) -> String? {
    guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
    return URL(filePath: path).standardized.path
  }

  static func isSessionName(_ name: String) -> Bool {
    name.hasPrefix("supa-") && UUID(uuidString: String(name.dropFirst(5))) != nil
      && name == name.lowercased()
  }
}

/// SupaCode's saved tab layout, read and never written (TAM-225). SupaCode keeps it as JSON in the `layoutsFile` value
/// of its preferences domain: per worktree path, panes and their tabs, each with an id, a title and the
/// terminal's working directory (schema 2, read on 6 December 2026).
nonisolated enum SupaCodeLayout {
  static let domain = "app.supabit.supacode"
  static let maxBytes = 4 * 1024 * 1024

  /// The tabs SupaCode saved, or nil when its preferences hold no readable layout.
  static func read() -> [SupaCodeTab]? {
    let value = CFPreferencesCopyAppValue("layoutsFile" as CFString, domain as CFString)
    if let data = value as? Data {
      return tabs(from: data)
    }
    if let text = value as? String {
      return tabs(from: Data(text.utf8))
    }
    return nil
  }

  private struct File: Decodable {
    let worktrees: [String: Worktree]
  }

  private struct Worktree: Decodable {
    let layout: Layout
  }

  private struct Layout: Decodable {
    let panes: [Pane]
  }

  private struct Pane: Decodable {
    let tabs: [Tab]
  }

  private struct Tab: Decodable {
    let id: String
    let title: String?
    let content: Content?
  }

  private struct Content: Decodable {
    let id: String?
    let state: State?
  }

  private struct State: Decodable {
    let terminal: Terminal?
  }

  private struct Terminal: Decodable {
    let workingDirectory: String?
  }

  /// Tabs in worktree order, then in pane and tab order. Titles become one line of plain text; a folder that is not
  /// an absolute path falls back to the worktree's.
  static func tabs(from data: Data) -> [SupaCodeTab]? {
    guard data.count <= maxBytes, let file = try? JSONDecoder().decode(File.self, from: data) else { return nil }
    var seen = Set<UUID>()
    var result: [SupaCodeTab] = []
    for (key, worktree) in file.worktrees.sorted(by: { $0.key < $1.key }) {
      guard let root = SupaCodeTab.standardized(key) else { continue }
      for tab in worktree.layout.panes.flatMap(\.tabs) {
        let sessionID = tab.content?.id.flatMap(UUID.init(uuidString:)) ?? UUID(uuidString: tab.id)
        guard let id = sessionID, seen.insert(id).inserted else { continue }
        let directory = tab.content?.state?.terminal?.workingDirectory
        let folder = directory.flatMap(SupaCodeTab.standardized) ?? root
        let title = tab.title.flatMap(LocalShell.tabName) ?? URL(filePath: folder).lastPathComponent
        result.append(SupaCodeTab(id: id, title: title, folder: folder, worktree: root))
      }
    }
    return result
  }
}

/// A SupaCode tab whose zmx session is running now, ready to open as a Workspace tab.
nonisolated struct SupaCodeCandidate: Equatable, Identifiable, Sendable {
  let tab: SupaCodeTab
  /// The session's socket as listed. Opening it checks it is still this socket.
  let socket: SocketIdentity
  /// The zmx installation whose socket directory holds the session (for example, SupaCode's bundled 0.8.1).
  let installation: ZmxInstallation

  var id: UUID {
    tab.id
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.tab == rhs.tab && lhs.socket == rhs.socket && lhs.installation.executable == rhs.installation.executable
  }
}

extension LocalWorkspace {
  /// SupaCode's tabs whose session is live in `directory` (zmx's socket directory), whose worktree and folder exist,
  /// and which are not open here already.
  nonisolated static func supaCodeCandidates(
    _ tabs: [SupaCodeTab], installations: [ZmxInstallation], open: Set<String>
  ) -> [SupaCodeCandidate] {
    tabs.compactMap { tab in
      guard !open.contains(tab.session), LocalRepositories.directoryExists(tab.worktree),
            LocalRepositories.directoryExists(tab.folder) else { return nil }
      for installation in installations {
        let path = installation.directory.appending(path: tab.session).path
        if let socket = SocketIdentity(path), !LocalZmx.isAbandoned(socket: path) {
          return SupaCodeCandidate(tab: tab, socket: socket, installation: installation)
        }
      }
      return nil
    }
  }

  /// The candidates for the import sheet, from SupaCode's saved layout and zmx's socket directory.
  func supaCodeCandidates(tabs: [SupaCodeTab]) -> [SupaCodeCandidate] {
    let open = Set(sessions.compactMap(\.supaCodeSession))
    return Self.supaCodeCandidates(tabs, installations: installations, open: open)
  }

  /// Records a tab for each chosen session that is still the socket listed, and returns them in order. Opening a tab
  /// attaches a viewer; nothing is typed, restarted or stopped.
  func importSupaCode(_ chosen: [SupaCodeCandidate]) -> [LocalShell] {
    var imported: [LocalShell] = []
    for candidate in chosen {
      let tab = candidate.tab
      let path = candidate.installation.directory.appending(path: tab.session).path
      guard !sessions.contains(where: { $0.supaCodeSession == tab.session }),
            SocketIdentity(path) == candidate.socket, !LocalZmx.isAbandoned(socket: path)
      else { continue }
      // Recorded as started by that installation, so restore finds the daemon through it (zmx 1.x support).
      var shell = LocalShell(id: UUID(), folder: tab.folder, agent: nil, startedBy: candidate.installation)
      shell.socket = candidate.socket
      shell.customTitle = tab.title
      shell.supaCodeSession = tab.session
      shell.supaCodeWorktree = tab.worktree
      imported.append(shell)
    }
    addImported(imported)
    return imported
  }
}

/// Resumable agents supported by Continue in New Terminal (TAM-225).
nonisolated enum SupaCodeAgent: String, Equatable, Sendable {
  case claude
  case codex
  case gemini

  var startAgent: StartAgent? {
    switch self {
    case .claude: .claude
    case .codex: .codex
    case .gemini: nil
    }
  }

  var displayName: String {
    switch self {
    case .claude: "Claude Code"
    case .codex: "Codex"
    case .gemini: "Antigravity (Gemini)"
    }
  }
}

/// The agent conversation an opened SupaCode tab runs, as a host on this Mac reports it (TAM-225). Workspace can
/// continue it in a new terminal of its own, once the user has stopped it in the old tab: Tamok never stops agents.
nonisolated struct SupaCodeConversation: Equatable, Sendable {
  let agent: SupaCodeAgent
  let id: String
  /// The working directory the host reported with the conversation, standardized; nil without one.
  let folder: String?

  init(agent: SupaCodeAgent, id: String, folder: String? = nil) {
    self.agent = agent
    self.id = id
    self.folder = folder
  }

  /// `claude --resume <id>`, `codex resume <id>`, or `agy --resume <id>`.
  var resumeArguments: [String] {
    switch agent {
    case .claude, .gemini: ["--resume", id]
    case .codex: ["resume", id]
    }
  }

  /// The host's row for the zmx session `name` (`zmx:<name>` or `zmx:<name>~<generation>`).
  static func row(for name: String, in sessions: [SessionSummary]) -> SessionSummary? {
    let prefix = "zmx:" + name
    return sessions.first { $0.id == prefix || $0.id.hasPrefix(prefix + "~") }
  }

  /// Claude Code, Codex, or Antigravity (`agy` / `gemini`) in the zmx session `name`, with its conversation id and
  /// working directory. OpenCode is not resumed.
  static func reported(for name: String, in sessions: [SessionSummary]) -> Self? {
    guard let session = row(for: name, in: sessions), let agent = SupaCodeAgent(rawValue: session.agent),
          let id = session.agentSessionID, UUID(uuidString: id) != nil else { return nil }
    let cwd = session.cwd.flatMap { $0.hasPrefix("file://") ? URL(string: $0)?.path : $0 }
    return Self(agent: agent, id: id, folder: cwd.flatMap(SupaCodeTab.standardized))
  }

  /// The folder to continue in: the reported working directory, existing and inside `worktree` (or `fallback`, such as
  /// the tab's recorded folder when it worked in a sibling worktree), with symbolic links resolved on both sides.
  func folder(inside worktree: String?, fallback: String? = nil) -> String? {
    guard let folder, LocalRepositories.directoryExists(folder) else { return nil }
    let resolved = URL(filePath: folder).resolvingSymlinksInPath().path
    for boundary in [worktree, fallback].compactMap(\.self) where LocalRepositories.directoryExists(boundary) {
      let root = URL(filePath: boundary).resolvingSymlinksInPath().path
      if resolved == root || resolved.hasPrefix(root.hasSuffix("/") ? root : root + "/") {
        return resolved
      }
    }
    return nil
  }

  /// Sessions in any terminal that still report this conversation. Continuing waits until there are none.
  func liveCopies(in sessions: [SessionSummary]) -> [SessionSummary] {
    sessions.filter { $0.agentSessionID?.lowercased() == id.lowercased() }
  }
}
