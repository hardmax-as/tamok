import Darwin
import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct LocalRostaExternalSyncTests {
  private let root = URL(filePath: "/private/tmp/rosta-ext-" + String(UUID().uuidString.prefix(8)))
  private let domain = "local.tamok.rosta-ext." + UUID().uuidString

  private func cleanUp(_ defaults: UserDefaults?) {
    defaults?.removePersistentDomain(forName: domain)
    try? FileManager.default.removeItem(at: root)
  }

  private func writeSessionMeta(
    dir: URL, cwd: String, command: String? = nil, title: String? = nil
  ) throws {
    let meta = command.map { "{\"cwd\":\"\(cwd)\",\"command\":\"\($0)\"}" } ?? "{\"cwd\":\"\(cwd)\"}"
    try RostaTestFiles.writePrivate(meta, to: dir.appending(path: "meta.json"))
    if let title {
      try RostaTestFiles.writePrivate("{\"title\":\"\(title)\"}", to: dir.appending(path: "labels.json"))
    }
  }

  private func seedFixtures(
    repoDir: URL, subDir: URL, otherDir: URL, rostaSessions: URL
  ) throws -> (LocalShell, [Int32]) {
    var openFDs: [Int32] = []
    let extDir = try LocalRosta.reserveSessionDirectory(named: "agent-worker-1", in: rostaSessions)
    try openFDs.append(RostaTestFiles.listen(at: extDir.appending(path: "keeper.v1").path))
    try writeSessionMeta(dir: extDir, cwd: subDir.path, command: "claude", title: "Agent Worker")

    let otherSessDir = try LocalRosta.reserveSessionDirectory(named: "outside-sess", in: rostaSessions)
    try openFDs.append(RostaTestFiles.listen(at: otherSessDir.appending(path: "keeper.v1").path))
    try writeSessionMeta(dir: otherSessDir, cwd: otherDir.path)

    let deadDir = try LocalRosta.reserveSessionDirectory(named: "dead-sess", in: rostaSessions)
    try close(RostaTestFiles.listen(at: deadDir.appending(path: "keeper.v1").path))
    try writeSessionMeta(dir: deadDir, cwd: repoDir.path)

    var existing = LocalShell(id: UUID(), folder: repoDir.path, backend: .rosta)
    let existingDir = try LocalRosta.reserveSessionDirectory(named: existing.name, in: rostaSessions)
    let existingSock = existingDir.appending(path: "keeper.v1").path
    try openFDs.append(RostaTestFiles.listen(at: existingSock))
    existing.socket = try #require(SocketIdentity(existingSock) as SocketIdentity?)
    return (existing, openFDs)
  }

  @Test func workspaceDiscoversExternalRostaSessionsWithoutDuplicatingOrStealingFocus() async throws {
    let defaults = try #require(UserDefaults(suiteName: domain))
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { cleanUp(defaults) }

    let repoDir = root.appending(path: "my-repo", directoryHint: .isDirectory)
    let subDir = repoDir.appending(path: "packages/host", directoryHint: .isDirectory)
    let otherDir = root.appending(path: "unrelated", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: otherDir, withIntermediateDirectories: true)
    let rostaSessions = root.appending(path: "rosta", directoryHint: .isDirectory)
    let attachLog = root.appending(path: "attach.log")
    try RostaTestFiles.makeExecutable("#!/bin/sh\nexit 0\n", at: root.appending(path: ".local/bin/tamok-keeper"))
    try RostaTestFiles.makeExecutable(
      "#!/bin/sh\necho \"$*\" >> '\(attachLog.path)'\n",
      at: root.appending(path: ".local/bin/tamok-host")
    )

    let (existing, openFDs) = try seedFixtures(
      repoDir: repoDir, subDir: subDir, otherDir: otherDir, rostaSessions: rostaSessions
    )
    defer { openFDs.forEach { close($0) } }

    try defaults.set(JSONEncoder().encode([existing]), forKey: "local.sessions")
    defaults.set([repoDir.path], forKey: "local.folders")
    defaults.set(repoDir.path, forKey: "local.selection")

    let env = ["TAMOK_DATA_DIR": root.path, "TAMOK_KEEPER_DIRECTORY": rostaSessions.path]
    let local = LocalWorkspace(
      defaults: defaults, home: root, environment: env, loginShell: "/bin/zsh", zmxCandidates: [], bundledHost: nil
    )
    defer { local.detach() }
    let workspace = Workspace(local: local)
    await workspace.start(restoring: nil)
    workspace.openLocalTab(existing)

    await local.refresh()

    let discovered = try #require(local.sessions.first { $0.name == "agent-worker-1" })
    #expect(discovered.effectiveBackend == .rosta && discovered.isExternalRosta)
    #expect(discovered.folder == repoDir.path && discovered.agent == .claude && discovered
      .customTitle == "Agent Worker")
    #expect(!local.sessions.contains { $0.name == "outside-sess" || $0.name == "dead-sess" })

    let tabs = workspace.layout.panes.compactMap(\.key)
    #expect(tabs.contains(Workspace.key(for: existing.id)) && tabs.contains(Workspace.key(for: discovered.id)))
    #expect(workspace.selection == Workspace.key(for: existing.id) && local.attachment(for: discovered.id) == nil)
    #expect(!(((try? String(contentsOf: attachLog, encoding: .utf8)) ?? "").contains("agent-worker-1")))

    await local.refresh()
    #expect(local.sessions.filter { $0.name == "agent-worker-1" }.count == 1)
    #expect(local.sessions.filter { $0.name == existing.name }.count == 1)
  }

  /// An agent CLI that updates itself in place can leave `proc_pidpath` failing with ENOENT for its processes
  /// started before the update, and discovery then reads the path the process was started from. macOS kills an
  /// ad-hoc signed process within a fraction of a second once its file is removed, so a test cannot keep one alive
  /// that way; this forces the `proc_pidpath` failure on a live child instead.
  @Test func agentExecutableFallsBackToTheStartedPathWhenProcPidpathFails() throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let agent = root.appending(path: "codex")
    let compiler = Process()
    compiler.executableURL = URL(filePath: "/usr/bin/cc")
    compiler.arguments = ["-x", "c", "-o", agent.path, "-"]
    let source = Pipe()
    compiler.standardInput = source
    try compiler.run()
    try source.fileHandleForWriting.write(contentsOf: Data("#include <unistd.h>\nint main(void) { sleep(20); }\n".utf8))
    try source.fileHandleForWriting.close()
    compiler.waitUntilExit()
    try #require(compiler.terminationStatus == 0)
    let child = Process()
    child.executableURL = agent
    try child.run()
    defer {
      child.terminate()
      child.waitUntilExit()
    }
    let pid = child.processIdentifier
    try #require(LocalRostaExternalDiscovery.executablePath(pid) == agent.path)

    let started = LocalRostaExternalDiscovery.executablePath(pid) { _ in nil }
    #expect(started.map { URL(filePath: $0).lastPathComponent } == "codex")
  }
}
