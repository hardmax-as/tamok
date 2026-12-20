import Foundation
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// Opening SupaCode's running sessions as Workspace tabs (TAM-225). SupaCode's layout is only read, and a tab only
/// attaches a viewer to the existing zmx session: nothing is restarted, typed or stopped.
@Suite(.timeLimit(.minutes(5)))
struct SupaCodeImportTests {
  static let first = UUID(uuidString: "11111111-2222-4333-8444-555555555555") ?? UUID()
  static let second = UUID(uuidString: "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE") ?? UUID()
  static let third = UUID(uuidString: "99999999-8888-4777-8666-555555555555") ?? UUID()

  /// SupaCode's `layoutsFile` in its schema 2 shape, with the variations seen in real files: a trailing slash on a
  /// worktree key, a tab without a working directory, split panes, and fields Workspace does not read.
  static func layout(home: String = "/Users/example") -> Data {
    Data("""
    {"schemaVersion": 2, "worktrees": {
      "\(home)/.supacode/repos/tamok/feat-import/": {"layout": {"focusedPaneID": "P1", "panes": [
        {"id": "P1", "selectedTabID": "\(first.uuidString)", "tabs": [
          {"id": "\(first.uuidString)", "title": "\\u001b[31mclaude\\u001b[0m\\nreview",
           "content": {"id": "C1", "state": {"kind": "terminal", "terminal": {
             "frozenGrid": {"backingHeight": 10, "backingWidth": 10, "columns": 80, "rows": 24, "scale": 2},
             "workingDirectory": "\(home)/.supacode/repos/tamok/feat-import/packages/host"}}}},
          {"id": "\(first.uuidString)", "title": "duplicate", "content": {"id": "C9"}},
          {"id": "not-a-uuid", "title": "ignored"}
        ]},
        {"id": "P2", "selectedTabID": "\(second.uuidString)", "tabs": [
          {"id": "\(second.uuidString)", "title": "codex", "content": {"id": "C2", "state": {"kind": "terminal",
           "terminal": {"workingDirectory": "relative/path"}}}}
        ]}
      ], "tree": {"root": {"kind": "split"}}}},
      "\(home)/mba": {"layout": {"focusedPaneID": "P3", "panes": [
        {"id": "P3", "selectedTabID": "\(third.uuidString)", "tabs": [
          {"id": "\(third.uuidString.lowercased())", "title": "", "content": {"id": "C3"}}
        ]}
      ], "tree": {"root": {"kind": "leaf", "leaf": "P3"}}}}
    }}
    """.utf8)
  }

  @Test func readsTabsInWorktreeOrderWithPlainTitlesAndFolders() throws {
    let tabs = try #require(SupaCodeLayout.tabs(from: Self.layout()))
    #expect(tabs.map(\.id) == [Self.first, Self.second, Self.third])
    #expect(tabs[0].title == "claude review")
    #expect(tabs[0].folder == "/Users/example/.supacode/repos/tamok/feat-import/packages/host")
    #expect(tabs[0].worktree == "/Users/example/.supacode/repos/tamok/feat-import")
    #expect(tabs[0].group == "tamok")
    #expect(tabs[0].session == "supa-11111111-2222-4333-8444-555555555555")
    // A relative working directory falls back to the worktree; an empty title to the folder's name.
    #expect(tabs[1].folder == "/Users/example/.supacode/repos/tamok/feat-import")
    #expect(tabs[2].title == "mba" && tabs[2].group == "mba")
    #expect(SupaCodeImportView.detail(tabs[0]) == "feat-import · host")
  }

  /// Folder names in the layout are untrusted: paths are standardized, groups keep same-named repositories apart, and
  /// control and bidirectional formatting characters never reach the sheet.
  @Test func pathsAreStandardizedAndShownAsPlainText() throws {
    let data = Data("""
    {"worktrees": {
      "/a/.supacode/repos/tamok/one/../two": {"layout": {"panes": [{"tabs": [{"id": "\(Self.first.uuidString)"}]}]}},
      "/b/.supacode/repos/tamok/three": {"layout": {"panes": [{"tabs": [{"id": "\(Self.second.uuidString)"}]}]}},
      "relative/key": {"layout": {"panes": [{"tabs": [{"id": "\(Self.third.uuidString)"}]}]}}
    }}
    """.utf8)
    let tabs = try #require(SupaCodeLayout.tabs(from: data))
    #expect(tabs.map(\.worktree) == ["/a/.supacode/repos/tamok/two", "/b/.supacode/repos/tamok/three"])
    #expect(tabs.map(\.groupPath) == ["/a/.supacode/repos/tamok", "/b/.supacode/repos/tamok"])
    #expect(tabs.map(\.group) == ["tamok", "tamok"])
    #expect(SupaCodeTab.plain("re\u{202E}po\u{0007}\u{001B}[31m") == "repo")
  }

  @Test func anUnreadableOrOversizedLayoutIsNotGuessedAt() {
    #expect(SupaCodeLayout.tabs(from: Data("not json".utf8)) == nil)
    #expect(SupaCodeLayout.tabs(from: Data(#"{"schemaVersion": 2}"#.utf8)) == nil)
    #expect(SupaCodeLayout.tabs(from: Data(count: SupaCodeLayout.maxBytes + 1)) == nil)
  }

  @Test func onlySupaCodeSessionNamesReplaceATabsOwnSession() {
    var shell = LocalShell(id: Self.first, folder: "/tmp")
    #expect(shell.name == "tamok-" + Self.first.uuidString.lowercased())
    shell.supaCodeSession = "supa-" + Self.second.uuidString.lowercased()
    #expect(shell.name == "supa-aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee")
    for name in ["supa-" + Self.second.uuidString, "supa-../x", "tamok-x", "supa-"] {
      shell.supaCodeSession = name
      #expect(shell.name == "tamok-" + Self.first.uuidString.lowercased(), "\(name)")
    }
  }

  /// Against real zmx: only a live session is offered, the tab attaches beside SupaCode's own client, and closing the
  /// tab leaves the session running.
  @MainActor
  @Test func aRunningSessionOpensAttachedAndOutlivesItsTab() async throws {
    let zmx = try ZmxFixture()
    defer { zmx.remove() }
    let root = zmx.root
    let tab = try #require(SupaCodeLayout.tabs(from: Self.layout(home: root.path))?.first)
    _ = zmx.run(["run", tab.session, "-d", "true"])
    defer { _ = zmx.run(["kill", tab.session]) }
    let list = zmx.list
    try await waitFor("SupaCode's session") { list().contains(tab.session) }
    // A stale socket file, as a killed daemon leaves it, is not offered.
    try StaleSocket.make(at: zmx.sockets.appending(path: "supa-" + Self.second.uuidString.lowercased()).path)

    let domain = "local.tamok.test." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let local = LocalWorkspace(
      defaults: defaults, home: root, environment: zmx.environment, zmxCandidates: [zmx.backend.executable]
    )
    await local.refresh()
    let tabs = try #require(SupaCodeLayout.tabs(from: Self.layout(home: root.path)))
    let candidates = local.supaCodeCandidates(tabs: tabs)
    #expect(candidates.map(\.id) == [Self.first])
    #expect(SupaCodeImportView.groups(candidates).map(\.name) == ["tamok"])
    // A session replaced between the list and the tap is not opened: its socket is no longer the one listed.
    _ = zmx.run(["kill", tab.session])
    try await waitFor("session gone") { !list().contains(tab.session) }
    _ = zmx.run(["run", tab.session, "-d", "true"])
    try await waitFor("replacement session") { list().contains(tab.session) }
    #expect(local.importSupaCode(candidates).isEmpty)
    let current = local.supaCodeCandidates(tabs: tabs)
    #expect(current.map(\.id) == [Self.first] && current != candidates)
    let shells = local.importSupaCode(current)
    let shell = try #require(shells.first)
    #expect(shells.count == 1 && shell.name == tab.session && shell.customTitle == "claude review")
    #expect(local.supaCodeCandidates(tabs: tabs).isEmpty)
    #expect(local.importSupaCode(current).isEmpty)
    #expect(shell.supaCodeWorktree == root.appending(path: ".supacode/repos/tamok/feat-import").standardized.path)
    let saved = try JSONDecoder().decode([LocalShell].self, from: #require(defaults.data(forKey: "local.sessions")))
    #expect(saved.map(\.name) == [tab.session])

    // SupaCode's label stays: attaching to an existing session with --labels would rewrite it.
    _ = zmx.run(["set", tab.session, "title=SupaCode"])
    local.display(visible: [shell.id], focused: shell.id)
    try await waitFor("Workspace's viewer attached") { list().contains("clients=1") }
    #expect(String(bytes: zmx.run(["get", tab.session]) ?? Data(), encoding: .utf8)?
      .trimmingCharacters(in: .whitespacesAndNewlines) == "title=SupaCode")
    local.closeAttachment(shell.id)
    try await waitFor("the viewer left") { list().contains("clients=0") }
    #expect(list().contains(tab.session))
    local.detach()
  }

  @Test func prefersContentUUIDOverTabUUIDForSplitOrMovedTabs() throws {
    let tabID = try #require(UUID(uuidString: "12345678-1234-4123-8123-1234567890AB"))
    let contentID = try #require(UUID(uuidString: "87654321-4321-4321-8321-BA0987654321"))
    let fallbackTabID = try #require(UUID(uuidString: "FEDCBA98-7654-4321-8765-FEDCBA987654"))
    let data = Data("""
    {"schemaVersion": 2, "worktrees": {
      "/Users/example/notes/": {"layout": {"panes": [{"tabs": [
        {"id": "\(tabID.uuidString)", "title": "moved tab",
         "content": {"id": "\(contentID.uuidString)", "state": {"kind": "terminal",
           "terminal": {"workingDirectory": "/Users/example/notes"}}}},
        {"id": "\(Self.first.uuidString)", "title": "duplicate content id",
         "content": {"id": "\(contentID.uuidString.lowercased())"}},
        {"id": "\(fallbackTabID.uuidString)", "title": "legacy content id",
         "content": {"id": "C1"}}
      ]}]}}
    }}
    """.utf8)
    let tabs = try #require(SupaCodeLayout.tabs(from: data))
    #expect(tabs.map(\.id) == [contentID, fallbackTabID])
    #expect(tabs[0].session == "supa-87654321-4321-4321-8321-ba0987654321")
    #expect(tabs[0].title == "moved tab")
    #expect(tabs[1].session == "supa-fedcba98-7654-4321-8765-fedcba987654")
  }

  private static func twoFolderLayout(folderA: URL, folderB: URL) -> Data {
    Data("""
    {"schemaVersion": 2, "worktrees": {
      "\(folderA.path)/": {"layout": {"panes": [{"tabs": [
        {"id": "\(third.uuidString)", "title": "agent a",
         "content": {"id": "\(first.uuidString)", "state": {"kind": "terminal",
           "terminal": {"workingDirectory": "\(folderA.path)"}}}}
      ]}]}},
      "\(folderB.path)/": {"layout": {"panes": [{"tabs": [
        {"id": "\(second.uuidString)", "title": "agent b",
         "content": {"id": "\(second.uuidString)", "state": {"kind": "terminal",
           "terminal": {"workingDirectory": "\(folderB.path)"}}}}
      ]}]}}
    }}
    """.utf8)
  }

  @MainActor
  @Test func openSupaCodeTabsRemembersMissingFoldersAndPopulatesEachLayout() async throws {
    let zmx = try ZmxFixture()
    defer { zmx.remove() }
    let folderA = zmx.root.appending(path: "notes")
    let folderB = zmx.root.appending(path: "docs")
    try FileManager.default.createDirectory(at: folderA, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)
    let tabs = try #require(SupaCodeLayout.tabs(from: Self.twoFolderLayout(folderA: folderA, folderB: folderB)))
    for tab in tabs {
      _ = zmx.run(["run", tab.session, "-d", "true"])
    }
    defer { tabs.forEach { _ = zmx.run(["kill", $0.session]) } }
    let list = zmx.list
    try await waitFor("both SupaCode sessions") { tabs.allSatisfy { list().contains($0.session) } }

    let domain = "local.tamok.test." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { defaults.removePersistentDomain(forName: domain) }
    let local = LocalWorkspace(
      defaults: defaults, home: zmx.root, environment: zmx.environment, zmxCandidates: [zmx.backend.executable]
    )
    await local.refresh()
    let workspace = Workspace(defaults: defaults, local: local)
    let candidates = local.supaCodeCandidates(tabs: tabs)
    #expect(candidates.count == 2)

    workspace.openSupaCodeTabs(candidates)
    defer { local.detach() }

    let (firstFolder, secondFolder) = (tabs[0].folder, tabs[1].folder)
    #expect(local.added.contains(firstFolder) && local.added.contains(secondFolder))
    #expect(workspace.contexts.folders[firstFolder]?.panes.compactMap(\.key).count == 1)
    #expect(workspace.contexts.folders[secondFolder]?.panes.compactMap(\.key).count == 1)
    #expect(workspace.contexts.path == firstFolder && workspace.contexts.back.count <= 1)
    #expect(local.attachments.count <= 1)

    try await waitFor("remembered folders discovered") {
      local.listsPlace(firstFolder) && local.listsPlace(secondFolder)
    }
  }

  /// Each step waits on a zmx subprocess, so it gets `Readiness.slowStep` under load.
  private func waitFor(_ what: String, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + Readiness.slowStep
    while !condition(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(50))
    }
    #expect(condition(), "\(what)")
  }
}

/// A private zmx socket folder with the installed zmx 0.8.1, and the folders the layout fixture names.
struct ZmxFixture {
  let root: URL
  let sockets: URL
  let environment: [String: String]
  let backend: ZmxInstallation

  init() throws {
    root = URL(fileURLWithPath: "/private/tmp/sci-" + String(UUID().uuidString.prefix(8)), isDirectory: true)
    sockets = root.appending(path: "s")
    try FileManager.default.createDirectory(
      at: sockets,
      withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )
    // Only tabs whose worktree and folder exist are offered.
    try FileManager.default.createDirectory(
      at: root.appending(path: ".supacode/repos/tamok/feat-import/packages/host"), withIntermediateDirectories: true
    )
    environment = ["HOME": root.path, "PATH": "/usr/bin:/bin", "ZMX_DIR": sockets.path, "SHELL": "/bin/sh"]
    backend = try #require(LocalZmx.resolve(
      home: root,
      environment: environment,
      candidates: ZmxInstallation.candidates()
    ))
  }

  func run(_ arguments: [String]) -> Data? {
    LocalCommand.read(backend.executable, arguments, environment: environment)
  }

  func list() -> String {
    String(bytes: run(["ls"]) ?? Data(), encoding: .utf8) ?? ""
  }

  func remove() {
    try? FileManager.default.removeItem(at: root)
  }
}

/// A socket file nothing listens on any more.
enum StaleSocket {
  static func make(at path: String) throws {
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    defer { close(descriptor) }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    try #require(bound == 0)
  }
}
