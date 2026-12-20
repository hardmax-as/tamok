import Darwin
import Foundation
import SwiftUI
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

private func makeTestExecutable(_ script: String, at url: URL) throws {
  try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data(script.utf8).write(to: url)
  try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
}

private func listenTestSocket(at path: String) throws -> Int32 {
  let fd = socket(AF_UNIX, SOCK_STREAM, 0)
  try #require(fd >= 0)
  var address = sockaddr_un()
  address.sun_family = sa_family_t(AF_UNIX)
  address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
  withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
  let bound = withUnsafePointer(to: &address) { pointer in
    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
    }
  }
  guard bound == 0, Darwin.listen(fd, 4) == 0 else {
    close(fd)
    throw CocoaError(.fileWriteUnknown)
  }
  return fd
}

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct LocalRostaBackendTests {
  private let root = URL(filePath: "/private/tmp/rosta-ws-" + String(UUID().uuidString.prefix(8)))
  private let domain = "local.tamok.rosta-test." + UUID().uuidString

  private func cleanUp(_ defaults: UserDefaults?) {
    defaults?.removePersistentDomain(forName: domain)
    try? FileManager.default.removeItem(at: root)
  }

  @Test func backendPreferenceDefaultsToRostaAndPersistsAcrossReload() throws {
    let defaults = try #require(UserDefaults(suiteName: domain))
    defer { cleanUp(defaults) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)

    let first = LocalWorkspace(defaults: defaults, home: root, environment: [:], zmxCandidates: [], bundledHost: nil)
    #expect(first.preferredBackend == .rosta)
    #expect(defaults.string(forKey: LocalWorkspace.terminalBackendKey) == nil)

    first.preferredBackend = .zmx
    #expect(defaults.string(forKey: LocalWorkspace.terminalBackendKey) == "zmx")

    let reloaded = LocalWorkspace(defaults: defaults, home: root, environment: [:], zmxCandidates: [], bundledHost: nil)
    #expect(reloaded.preferredBackend == .zmx)
  }

  @Test func legacyLocalShellJSONDecodesAsZmxAndSupaCodeStaysZmx() throws {
    let id = UUID()
    let legacyJSON = """
    {"id":"\(id.uuidString)","folder":"/tmp/project","customTitle":"Old Tab"}
    """
    let decoded = try JSONDecoder().decode(LocalShell.self, from: Data(legacyJSON.utf8))
    #expect(decoded.backend == nil)
    #expect(decoded.effectiveBackend == .zmx)
    #expect(decoded.name == "tamok-" + id.uuidString.lowercased())

    let supaName = "supa-" + UUID().uuidString.lowercased()
    let supaShell = LocalShell(id: id, folder: "/tmp/project", backend: .rosta, supaCodeSession: supaName)
    #expect(supaShell.effectiveBackend == .zmx)
    #expect(supaShell.name == supaName)

    let rostaShell = LocalShell(id: id, folder: "/tmp/project", backend: .rosta)
    #expect(rostaShell.effectiveBackend == .rosta)
    #expect(rostaShell.name.hasPrefix("r-"))
    #expect(rostaShell.name.count == 12)
  }

  @Test func localRostaResolvesBundledLocalAndOverridePaths() throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { cleanUp(nil) }
    let dataDir = root.appending(path: "data", directoryHint: .isDirectory)
    #expect(LocalRosta.resolve(home: root, hostConfigDirectory: dataDir, environment: [:], bundledHost: nil) == nil)

    let appURL = root.appending(path: "Tamok Workspace.app", directoryHint: .isDirectory)
    let bundledKeeper = appURL.appending(path: "Contents/Helpers/TamokHost.app/Contents/MacOS/tamok-keeper")
    let bundledHostBin = appURL.appending(path: "Contents/Helpers/TamokHost.app/Contents/MacOS/tamok-host")
    try makeTestExecutable("#!/bin/sh\nexit 0\n", at: bundledKeeper)
    try makeTestExecutable("#!/bin/sh\nexit 0\n", at: bundledHostBin)
    let bundled = BundledHostInstallation(app: appURL, home: root, identifier: "local.tamok.test")
    let fromBundle = try #require(
      LocalRosta.resolve(home: root, hostConfigDirectory: dataDir, environment: [:], bundledHost: bundled)
    )
    #expect(fromBundle.keeperExecutable == bundledKeeper.path)
    #expect(fromBundle.rostaExecutable == bundledHostBin.path)
    #expect(fromBundle.attachArguments(for: "r-0123456789") == ["rosta", "attach", "r-0123456789"])
    #expect(fromBundle.sessionsDirectory.path == dataDir.appending(path: "rosta").path)

    let localKeeper = root.appending(path: ".local/bin/tamok-keeper")
    let localRosta = root.appending(path: ".local/bin/rosta")
    try makeTestExecutable("#!/bin/sh\nexit 0\n", at: localKeeper)
    try makeTestExecutable("#!/bin/sh\nexit 0\n", at: localRosta)
    let fromLocal = try #require(
      LocalRosta.resolve(home: root, hostConfigDirectory: dataDir, environment: [:], bundledHost: nil)
    )
    #expect(fromLocal.keeperExecutable == localKeeper.path)
    #expect(fromLocal.attachArguments(for: "r-0123456789") == ["attach", "r-0123456789"])

    let customKeeper = root.appending(path: "custom/tamok-keeper")
    try makeTestExecutable("#!/bin/sh\nexit 0\n", at: customKeeper)
    let customDir = root.appending(path: "custom-rosta")
    let overridden = try #require(LocalRosta.resolve(
      home: root, hostConfigDirectory: dataDir,
      environment: ["TAMOK_KEEPER_EXECUTABLE": customKeeper.path, "TAMOK_KEEPER_DIRECTORY": customDir.path],
      bundledHost: bundled
    ))
    #expect(overridden.keeperExecutable == customKeeper.path)
    #expect(overridden.sessionsDirectory.path == customDir.path)
  }

  @Test func privateDirectoryCreationEnforces0700AndRejectsSymlinks() throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { cleanUp(nil) }

    let privateDir = root.appending(path: "safe-rosta", directoryHint: .isDirectory)
    try LocalRosta.ensurePrivateDirectory(privateDir)
    var info = stat()
    try #require(lstat(privateDir.path, &info) == 0)
    #expect((info.st_mode & 0o777) == 0o700)

    let targetDir = root.appending(path: "outside", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: false)
    let symlinkDir = root.appending(path: "symlink-rosta", directoryHint: .isDirectory)
    try FileManager.default.createSymbolicLink(at: symlinkDir, withDestinationURL: targetDir)
    #expect(throws: LocalRosta.DirectoryError.self) {
      try LocalRosta.ensurePrivateDirectory(symlinkDir)
    }
  }

  @Test func workspaceDefaultsToRostaWithoutAutomaticZmxFallbackAndHonorsExplicitOptIn() async throws {
    let defaults = try #require(UserDefaults(suiteName: domain))
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { cleanUp(defaults) }

    let sockets = root.appending(path: "zmx-sockets")
    try FileManager.default.createDirectory(at: sockets, withIntermediateDirectories: false)
    let fakeZmx = root.appending(path: "bin/zmx")
    try makeTestExecutable("""
    #!/bin/sh
    [ "$#" = 1 ] && [ "$1" = version ] && printf 'zmx\\t1.0.2\\nsocket_dir\\t\(sockets.path)\\n'
    exit 0
    """, at: fakeZmx)

    // No automatic fallback to zmx when Tamok Rosta is unavailable.
    let zmxOnly = LocalWorkspace(
      defaults: defaults, home: root, environment: ["TAMOK_DATA_DIR": root.path],
      zmxCandidates: [fakeZmx.path], bundledHost: nil
    )
    await zmxOnly.refresh()
    #expect(zmxOnly.rosta == nil && zmxOnly.activeStartBackend == nil && !zmxOnly.canStart)
    // Explicit user opt-in still permits starting new zmx terminals when zmx is installed.
    zmxOnly.preferredBackend = .zmx
    #expect(zmxOnly.activeStartBackend == .zmx && zmxOnly.canStart)
    defaults.removeObject(forKey: LocalWorkspace.terminalBackendKey)

    try makeTestExecutable("#!/bin/sh\nexit 0\n", at: root.appending(path: ".local/bin/tamok-keeper"))
    try makeTestExecutable("#!/bin/sh\nexit 0\n", at: root.appending(path: ".local/bin/tamok-host"))

    let rostaOnly = LocalWorkspace(
      defaults: defaults, home: root, environment: ["TAMOK_DATA_DIR": root.path],
      zmxCandidates: [], bundledHost: nil
    )
    await rostaOnly.refresh()
    #expect(rostaOnly.backend == nil && rostaOnly.activeStartBackend == .rosta && rostaOnly.canStart)
    rostaOnly.preferredBackend = .zmx
    #expect(rostaOnly.activeStartBackend == nil && !rostaOnly.canStart)
    rostaOnly.preferredBackend = .rosta
    #expect(rostaOnly.activeStartBackend == .rosta && rostaOnly.canStart)

    let both = LocalWorkspace(
      defaults: defaults, home: root, environment: ["TAMOK_DATA_DIR": root.path],
      zmxCandidates: [fakeZmx.path], bundledHost: nil
    )
    await both.refresh()
    #expect(both.activeStartBackend == .rosta)
    both.preferredBackend = .zmx
    #expect(both.activeStartBackend == .zmx)
    both.preferredBackend = .rosta
    #expect(both.activeStartBackend == .rosta)

    let renderer = ImageRenderer(content: WorkspaceSettingsView(local: both).padding())
    renderer.scale = 1
    #expect(renderer.cgImage != nil)
  }
}

@MainActor
@Suite(.timeLimit(.minutes(5)))
struct LocalRostaLifecycleTests {
  private let root = URL(filePath: "/private/tmp/rosta-lc-" + String(UUID().uuidString.prefix(8)))
  private let domain = "local.tamok.rosta-lc." + UUID().uuidString

  private func cleanUp(_ defaults: UserDefaults?) {
    defaults?.removePersistentDomain(forName: domain)
    try? FileManager.default.removeItem(at: root)
  }

  private func prepareFakeToolchain(keeperLog: URL, attachLog: URL) throws {
    let fakeKeeper = root.appending(path: ".local/bin/tamok-keeper")
    try makeTestExecutable("""
    #!/usr/bin/env python3
    import os, socket, sys, time
    with open(\(String(reflecting: keeperLog.path)), "a") as f:
        f.write(" ".join(sys.argv[1:]) + "\\n")
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.bind("keeper.v1")
    os.chmod("keeper.v1", 0o600)
    s.listen(4)
    time.sleep(3)
    """, at: fakeKeeper)
    let fakeHost = root.appending(path: ".local/bin/tamok-host")
    try makeTestExecutable("""
    #!/bin/sh
    printf '%s|%s\\n' "$TAMOK_KEEPER_DIRECTORY" "$*" >> '\(attachLog.path)'
    """, at: fakeHost)
  }

  @Test func rostaStartLaunchesKeeperAndAttachesViewer() async throws {
    let defaults = try #require(UserDefaults(suiteName: domain))
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { cleanUp(defaults) }

    let workDir = root.appending(path: "work", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: false)
    let rostaSessions = root.appending(path: "rosta", directoryHint: .isDirectory)
    let keeperLog = root.appending(path: "keeper.log")
    let attachLog = root.appending(path: "attach.log")
    try prepareFakeToolchain(keeperLog: keeperLog, attachLog: attachLog)

    let env = ["TAMOK_DATA_DIR": root.path, "TAMOK_KEEPER_DIRECTORY": rostaSessions.path]
    let local = LocalWorkspace(
      defaults: defaults, home: root, environment: env, loginShell: "/bin/zsh", zmxCandidates: [], bundledHost: nil
    )
    defer { local.detach() }
    await local.refresh()

    let shell = try #require(local.start(in: workDir.path))
    #expect(shell.effectiveBackend == .rosta)
    await local.finishStartingTerminals()
    #expect(local.sessions.first { $0.id == shell.id }?.socket != nil)

    let deadline = ContinuousClock.now + .seconds(5)
    while ((try? String(contentsOf: attachLog, encoding: .utf8)) ?? "").isEmpty, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(25))
    }
    let keeperText = try String(contentsOf: keeperLog, encoding: .utf8)
    #expect(keeperText.contains("--managed-shell /bin/zsh \(workDir.path)"))
    let attachText = try String(contentsOf: attachLog, encoding: .utf8)
    #expect(attachText.contains("\(rostaSessions.path)|rosta attach \(shell.name)"))

    let scripted = try #require(local.start(in: workDir.path, script: "echo hello"))
    await local.finishStartingTerminals()
    let keeperAfter = try String(contentsOf: keeperLog, encoding: .utf8)
    #expect(keeperAfter.contains("--managed-shell /bin/zsh \(workDir.path) -- /bin/zsh -i -c echo hello"))
    #expect(scripted.effectiveBackend == .rosta)
  }

  @Test func rostaRestoreReattachesLiveSocketAndMarksAbandonedEnded() async throws {
    let defaults = try #require(UserDefaults(suiteName: domain))
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { cleanUp(defaults) }

    let workDir = root.appending(path: "work", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: false)
    let rostaSessions = root.appending(path: "rosta", directoryHint: .isDirectory)
    let attachLog = root.appending(path: "attach.log")
    try prepareFakeToolchain(keeperLog: root.appending(path: "keeper.log"), attachLog: attachLog)

    var liveShell = LocalShell(id: UUID(), folder: workDir.path, backend: .rosta)
    let liveDir = try LocalRosta.reserveSessionDirectory(named: liveShell.name, in: rostaSessions)
    let liveSock = liveDir.appending(path: "keeper.v1").path
    let liveFD = try listenTestSocket(at: liveSock)
    defer { close(liveFD) }
    liveShell.socket = try #require(SocketIdentity(liveSock) as SocketIdentity?)

    var deadShell = LocalShell(id: UUID(), folder: workDir.path, backend: .rosta)
    let deadDir = try LocalRosta.reserveSessionDirectory(named: deadShell.name, in: rostaSessions)
    let deadSock = deadDir.appending(path: "keeper.v1").path
    let deadFD = try listenTestSocket(at: deadSock)
    deadShell.socket = try #require(SocketIdentity(deadSock) as SocketIdentity?)
    close(deadFD)

    try defaults.set(JSONEncoder().encode([liveShell, deadShell]), forKey: "local.sessions")
    let env = ["TAMOK_DATA_DIR": root.path, "TAMOK_KEEPER_DIRECTORY": rostaSessions.path]
    let restored = LocalWorkspace(
      defaults: defaults, home: root, environment: env, loginShell: "/bin/zsh", zmxCandidates: [], bundledHost: nil
    )
    defer { restored.detach() }
    await restored.refresh()
    restored.display(visible: [liveShell.id, deadShell.id], focused: liveShell.id)

    #expect(!restored.hasEnded(liveShell))
    #expect(restored.hasEnded(deadShell))
    let deadline = ContinuousClock.now + .seconds(5)
    while !(((try? String(contentsOf: attachLog, encoding: .utf8)) ?? "").contains(liveShell.name)),
          ContinuousClock.now < deadline
    {
      try await Task.sleep(for: .milliseconds(25))
    }
    let attachText = try String(contentsOf: attachLog, encoding: .utf8)
    #expect(attachText.contains("\(rostaSessions.path)|rosta attach \(liveShell.name)"))
    #expect(!attachText.contains(deadShell.name))
  }

  @Test func resourceEntryMatchesRostaShellToKeeperSessionID() async throws {
    let defaults = try #require(UserDefaults(suiteName: domain))
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { cleanUp(defaults) }

    let rostaShell = LocalShell(id: UUID(), folder: root.path, backend: .rosta)
    let zmxShell = LocalShell(id: UUID(), folder: root.path, backend: .zmx)
    try defaults.set(JSONEncoder().encode([rostaShell, zmxShell]), forKey: "local.sessions")
    let local = LocalWorkspace(defaults: defaults, home: root, environment: [:], zmxCandidates: [], bundledHost: nil)
    let server = SettingsServer(lookups: nil, undecided: false)
    let workspace = try Workspace(
      makeTransport: { _, _ in SettingsTransport(server: server) },
      records: OneRecord(endpoint: HostEndpoint(userInput: "http://127.0.0.1:47800")),
      local: local
    )
    await workspace.start(restoring: nil)
    let deadline = ContinuousClock.now + Readiness.deadline
    while workspace.localHosts.isEmpty, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    let host = try #require(workspace.localHosts.first)

    let rostaUsage = SessionResourceUsage(cpuPercent: 42.5, memoryBytes: 512 * 1_048_576, processes: 3, unreadable: 0)
    let zmxUsage = SessionResourceUsage(cpuPercent: 18.0, memoryBytes: 128 * 1_048_576, processes: 2, unreadable: 0)
    let rostaHostID = "keeper:" + rostaShell.name
    let zmxHostID = "zmx:" + zmxShell.name

    host.store.apply(.sessionUpdated(seq: 2, session: SessionSummary(
      id: rostaHostID, title: "rosta", agent: "terminal", source: "keeper", cwd: root.path,
      state: .working, statusSource: .programStatus, updatedAt: Date(), preview: nil
    )))
    host.store.apply(.sessionUpdated(seq: 3, session: SessionSummary(
      id: zmxHostID, title: "zmx", agent: "terminal", source: "zmx", cwd: root.path,
      state: .idle, statusSource: .programStatus, updatedAt: Date(), preview: nil
    )))
    host.store.apply(.sessionResources(SessionResources(
      asOf: Date(),
      sessions: [rostaHostID: rostaUsage, zmxHostID: zmxUsage]
    )))

    #expect(workspace.resourceEntry(for: Workspace.key(for: rostaShell.id))?.usage == rostaUsage)
    #expect(workspace.resourceEntry(for: Workspace.key(for: zmxShell.id))?.usage == zmxUsage)
  }

  @Test func wideRostaTransportFramesEncode220x70AndClampBounds() {
    #expect(LocalRostaTransport.clampColumns(220) == 220)
    #expect(LocalRostaTransport.clampRows(70) == 70)
    #expect(LocalRostaTransport.clampColumns(999) == 500)
    #expect(LocalRostaTransport.clampRows(999) == 200)
    #expect(LocalRostaTransport.clampColumns(0) == 1)
    #expect(LocalRostaTransport.clampRows(0) == 1)
    #expect(LocalRostaTransport.attachFrame(columns: 220, rows: 70, wide: true) == [1, 0x4E, 0, 0, 0, 220, 0, 70])
    #expect(LocalRostaTransport.resizeFrame(columns: 260, rows: 80, wide: true) == [1, 0x51, 0, 0, 1, 4, 0, 80])
    #expect(LocalRostaTransport.attachFrame(columns: 220, rows: 70, wide: false) == [1, 0x4C, 160, 64])
    #expect(LocalRostaTransport.resizeFrame(columns: 220, rows: 70, wide: false) == [1, 0x52, 160, 64])
  }
}
