import AppKit
import Foundation
import TamokProtocol
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct ConversationTitleTests {
  @Test func verifiedIDsAndPlainBoundedLabels() {
    let id = UUID()
    let other = UUID()
    #expect(LocalConversationTitle.terminal("Conversation | A", directory: "A") == "Conversation")
    #expect(LocalConversationTitle.terminal("A", directory: "A") == nil)
    #expect(LocalConversationTitle.terminal(id.uuidString, directory: "A") == nil)
    #expect(LocalConversationTitle.terminal("✳ Codex | A", directory: "A") == nil)
    let transcript = """
    {"type":"custom-title","sessionId":"\(id)","customTitle":"Chosen name"}
    {"type":"ai-title","sessionId":"\(id)","aiTitle":"Later suggestion"}
    {"type":"custom-title","sessionId":"\(other)","customTitle":"Neighbour"}
    """
    #expect(LocalConversationTitle.claudeTitle(in: Data(transcript.utf8), id: id) == "Chosen name")
    for generic in ["", "✳ Claude Code", "Codex", "zsh", "a\u{1b}[2Jb", "bad\u{202e}title", "two\nlines"] {
      #expect(LocalConversationTitle.clean(generic) == nil)
    }
    #expect(LocalConversationTitle.clean(String(repeating: "a", count: 1024))?.count == 120)
  }

  @Test(.enabled(if: ZmxInstallation.candidates().contains(where: FileManager.default.isExecutableFile(atPath:))))
  func manuallyStartedAgentsOwnTheirTitlesUntilExit() async throws {
    let fixture = try TitleFixture()
    defer { fixture.remove() }
    let local = fixture.local
    let workspace = Workspace(local: local)
    await workspace.start(restoring: nil)
    await local.refresh()
    let backend = try #require(local.backend)
    try #require(backend.directory.path == fixture.sockets.path)
    workspace.chooseFolder(fixture.root.path)
    defer {
      local.detach()
      for shell in local.sessions {
        _ = LocalCommand.read(
          backend.executable,
          ["kill", "--force", shell.name],
          environment: fixture.environment
        )
      }
    }
    let window = FixtureKeyboardWindow()
    window.fixtureIsKey = true
    defer { window.contentView = nil }
    func manual(_ command: String) async throws -> LocalShell {
      try await startManually(command, workspace: workspace, window: window, fixture: fixture)
    }
    let claude = try await manual("./claude job-claude")
    let first = try #require(workspace.layout.focused?.id)
    try await eventually("PID-bound conversation") { local.title(for: claude) == "First conversation" }
    let codex = try await manual("./codex job-codex")
    try fixture.write("use-title", "")
    try await eventually("same-PTY conversation title") { local.title(for: codex) == "Second conversation" }
    workspace.layout.focus(first)
    #expect(local.activeID == claude.id && local.title(for: claude) == "First conversation")
    try Data().write(to: fixture.root.appending(path: "finish"))
    try await eventually("both foreground jobs exited") {
      local.title(for: claude) == claude.title && local.title(for: codex) == codex.title
    }
    let service = try await manual("./codex app-server")
    try await eventually("service emitted its fixture output") {
      FileManager.default.fileExists(atPath: fixture.root.appending(path: "service-emitted").path)
    }
    #expect(local.title(for: service) == service.title)
    #expect(local.sessions.count == 3)
  }

  private func startManually(
    _ command: String, workspace: Workspace, window: FixtureKeyboardWindow, fixture: TitleFixture
  ) async throws -> LocalShell {
    workspace.newTerminal()
    let terminal = try #require(workspace.local?.terminal)
    window.contentView = terminal
    try #require(!window.isVisible && window.makeFirstResponder(terminal))
    await fixture.local.finishStartingTerminals()
    let shell = try #require(workspace.localShell(workspace.selection))
    let socket = try #require(shell.socket)
    let backend = try #require(fixture.local.backend)
    let root = await LocalTitleProcess.root(
      name: shell.name, socket: socket, backend: backend, environment: fixture.environment
    )
    let owner = try #require(root, "Private socket must identify its interactive child")
    try await eventually("disposable shell prompt for " + command) {
      FileManager.default.fileExists(atPath: fixture.root.appending(path: "prompt-\(owner.pid)").path)
    }
    terminal.insertText(command + "\r")
    return shell
  }

  private func eventually(_ step: String, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(15)
    while !condition() {
      try #require(ContinuousClock.now < deadline, "Timed out waiting for \(step)")
      try await Task.sleep(for: .milliseconds(50))
    }
  }
}

@MainActor
private struct TitleFixture {
  let domain = UUID().uuidString
  let root: URL
  let sockets: URL
  let defaults: UserDefaults
  let environment: [String: String]
  let local: LocalWorkspace

  init() throws {
    root = URL(filePath: "/private/tmp/t123-" + domain.prefix(8))
    sockets = root.appending(path: "sockets")
    defaults = try #require(UserDefaults(suiteName: domain))
    environment = ["ZMX_DIR": sockets.path, "HOME": root.path, "PATH": "/usr/bin:/bin", "TAMOK_DATA_DIR": root.path]
    let login = root.appending(path: "plain-shell")
    local = LocalWorkspace(
      defaults: defaults,
      home: root,
      environment: environment,
      loginShell: login.path,
      zmxCandidates: ZmxInstallation.candidates()
    )
    local.preferredBackend = .zmx
    for path in ["sockets", ".claude/sessions"] {
      try FileManager.default.createDirectory(at: root.appending(path: path), withIntermediateDirectories: true)
    }
    try write("config.json", #"{"port":0}"#)
    try write("fixture-rc", #"PROMPT_COMMAND=': > "$HOME/prompt-$$"'"#)
    try write("plain-shell", "#!/bin/sh\nexec /bin/bash --noprofile --rcfile \"$HOME/fixture-rc\" -i\n")
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: login.path)
    for name in ["claude", "codex"] {
      let binary = root.appending(component: name)
      try FileManager.default.copyItem(at: URL(filePath: "/bin/bash"), to: binary)
      // macOS kills relocated platform binaries. Sign only these two disposable copies.
      for flags in [["--remove-signature"], ["--sign", "-", "--identifier", "org.example.title-fixture"]] {
        try #require(LocalCommand.read("/usr/bin/codesign", ["--force"] + flags + [binary.path]) != nil)
      }
    }
    let wait = #"while [ ! -e "$HOME/finish" ]; do /bin/sleep .2; done"#
    try write("job-claude", """
    /usr/bin/printf '{"pid":%s,"sessionId":"\(UUID())","cwd":"%s","startedAt":%s,"name":"First conversation"}' \\
      "$$" "$PWD" "$(/usr/bin/perl -MTime::HiRes=time -e 'print int(time*1000)')" > "$HOME/.claude/sessions/$$.json"
    \(wait)
    """)
    try write("app-server", """
    sleep 1
    printf '\\033]2;Unrelated conversation\\007SERVICE-WITNESS\\n'
    : > "$HOME/service-emitted"
    sleep 10
    """)
    try write("job-codex", """
    while [ ! -e "$HOME/use-title" ] && [ ! -e "$HOME/finish" ]; do /bin/sleep .2; done
    while [ ! -e "$HOME/finish" ]; do
      printf '\\033]2;Second conversation | %s\\007' "${PWD##*/}"
      /bin/sleep .2
    done
    """)
  }

  func write(_ name: String, _ text: String) throws {
    try Data(text.utf8).write(to: root.appending(path: name))
  }

  func remove() {
    defaults.removePersistentDomain(forName: domain)
    try? FileManager.default.removeItem(at: root)
  }
}
