import Darwin
import Foundation
import TamokProtocol
@testable import TamokWorkspace
import Testing

@Suite(.timeLimit(.minutes(5)))
struct LocalZmxTests {
  @Test func finderInstallsAreProbedForCompatibilityBeforeFallback() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let finder = ["PATH": "/usr/bin:/bin"]
    let standalone = root.appending(path: ".local/bin/zmx")
    try FileManager.default.createDirectory(
      at: standalone.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    let candidates = ZmxInstallation.candidates(home: root)
    #expect(candidates == [standalone.path, "/opt/homebrew/bin/zmx", "/usr/local/bin/zmx", ZmxInstallation.bundled])
    let fallback = root.appending(path: "old-install/zmx")
    try FileManager.default.createDirectory(at: fallback.deletingLastPathComponent(), withIntermediateDirectories: true)
    let paths = [standalone.path, fallback.path]
    try probe("2.0.0", at: standalone)
    #expect(LocalZmx.resolve(home: root, environment: finder, candidates: paths) == nil)
    try probe("0.8.1", at: fallback)
    #expect(LocalZmx.resolve(home: root, environment: finder, candidates: paths)?.executable == fallback.path)
    try probe("1.0.2", at: standalone)
    try FileManager.default.removeItem(at: fallback)
    let resolved = try #require(LocalZmx.resolve(home: root, environment: finder, candidates: paths))
    #expect(resolved.executable == standalone.path)
    #expect(resolved.abi == .version1)
    #expect(resolved.directory.path == "/private/tmp/fixture-sockets")
    #expect(ZmxInstallation(executable: standalone.path, versionOutput: "zmx\t0.8.1\nsocket_dir\trelative") == nil)
  }

  private func probe(_ version: String, at url: URL) throws {
    let fixture = """
    #!/bin/sh
    [ "$#" = 1 ] && [ "$1" = version ] || exit 1
    printf 'zmx\\t\\t\(version)\\nsocket_dir\\t/private/tmp/fixture-sockets\\n'

    """
    try Data(fixture.utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
  }
}

/// A restored tab attaches through the zmx installation that started its daemon, not the one new terminals use.
@Suite(.timeLimit(.minutes(5)))
struct LocalZmxRestoreTests {
  /// A fake zmx CLI. `version` reports its socket directory; any other command records its executable, first
  /// argument and `ZMX_DIR` in `calls`, then exits, as a viewer whose daemon went away would.
  private struct FakeZmx {
    let executable: String
    let sockets: URL

    init(_ name: String, version: String, sockets: String? = nil, root: URL, daemonAnswers: Bool = true) throws {
      let bin = root.appending(path: name)
      self.sockets = root.appending(path: sockets ?? name + "-sockets")
      for directory in [bin, self.sockets] where !FileManager.default.fileExists(atPath: directory.path) {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
      }
      executable = bin.appending(path: "zmx").path
      let script = """
      #!/bin/sh
      if [ "$#" = 1 ] && [ "$1" = version ]; then
        printf 'zmx\\t\(version)\\nsocket_dir\\t\(self.sockets.path)\\n'; exit 0
      fi
      if [ "$1" = ls ] && [ -S "$ZMX_DIR/t" ] && \(daemonAnswers ? "true" : "false"); then
        printf 'name=t\\tpid=1\\tclients=0\\n'
      fi
      printf '%s %s %s\\n' "$0" "$1" "$ZMX_DIR" >> '\(root.path)/calls'

      """
      try Data(script.utf8).write(to: URL(filePath: executable))
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable)
    }
  }

  private let root = URL(filePath: "/private/tmp/zr-" + String(UUID().uuidString.prefix(8)))
  private let domain = UUID().uuidString

  @Test func aZeroEightOneTabReattachesAfterOneXIsInstalledInFront() async throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { cleanUp() }
    let modern = try FakeZmx("new", version: "1.0.2", root: root)
    let legacy = try FakeZmx("old", version: "0.8.1", root: root)
    // Saved before zmx 1.x support: no recorded installation, its daemon listening in 0.8.1's directory.
    var shell = LocalShell(id: UUID(), folder: root.path)
    let daemon = try listen(at: legacy.sockets.appending(path: shell.name).path)
    defer { close(daemon) }
    shell.socket = try #require(SocketIdentity(legacy.sockets.appending(path: shell.name).path))
    let local = try workspace(saving: [shell], candidates: [modern.executable, legacy.executable])
    defer { local.detach() }
    await local.refresh()
    #expect(local.backend?.executable == modern.executable, "new terminals start in 1.x")
    local.display(visible: [shell.id], focused: shell.id)
    #expect(!local.hasEnded(shell))
    let calls = try await calls(attaching: 1)
    let attach = try #require(calls.first { $0.command == "attach" })
    #expect(attach.zmx == "old" && attach.directory.hasPrefix(legacy.sockets.path + "/.t-"))
    #expect(calls.allSatisfy { $0.zmx == "old" }, "the title read lists through 0.8.1 too: \(calls)")
  }

  /// zmx upgraded in place from 0.8.1 to 1.x while a tab's 0.8.1 daemon keeps running. The path and the socket
  /// still match, but the CLI at the path no longer speaks that daemon's protocol: the tab ends, and nothing is
  /// handed to the new CLI.
  @Test func aCLIUpgradedInPlaceDoesNotAttachTheDaemonItStartedBefore() async throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { cleanUp() }
    let legacy = try FakeZmx("old", version: "0.8.1", root: root)
    let before = try #require(LocalZmx.resolve(home: root, environment: [:], candidates: [legacy.executable]))
    let current = LocalShell(id: UUID(), folder: root.path, agent: nil, startedBy: before)
    var shells: [LocalShell] = []
    var daemons: [Int32] = []
    defer { daemons.forEach { close($0) } }
    for var shell in [current, LocalShell(id: UUID(), folder: root.path, zmx: legacy.executable)] {
      let path = legacy.sockets.appending(path: shell.name).path
      try daemons.append(listen(at: path))
      shell.socket = try #require(SocketIdentity(path))
      shells.append(shell)
    }
    #expect(shells[0].zmxProtocol == .packed081)
    _ = try FakeZmx("old", version: "1.0.2", root: root)
    let local = try workspace(saving: shells, candidates: [legacy.executable])
    defer { local.detach() }
    await local.refresh()
    #expect(local.backend?.executable == legacy.executable && local.backend?.abi == .version1)
    local.display(visible: [shells[0].id], focused: shells[0].id)
    #expect(local.hasEnded(shells[0]) && local.attachment(for: shells[0].id) == nil)
    // A tab that names the executable without a protocol cannot prove which one started it.
    local.display(visible: [shells[1].id], focused: shells[1].id)
    #expect(local.hasEnded(shells[1]) && local.attachment(for: shells[1].id) == nil)
    let recorded = (try? String(contentsOf: root.appending(path: "calls"), encoding: .utf8)) ?? ""
    #expect(recorded.isEmpty, "the upgraded CLI received \(recorded)")
  }

  @Test(arguments: [false, true])
  func attachRequiresTheCurrentCLIAndALiveDaemonReplyAfterRefresh(upgraded: Bool) async throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { cleanUp() }
    let legacy = try FakeZmx("old", version: "0.8.1", root: root)
    let installation = try #require(LocalZmx.resolve(home: root, environment: [:], candidates: [legacy.executable]))
    var shell = LocalShell(id: UUID(), folder: root.path, agent: nil, startedBy: installation)
    let path = legacy.sockets.appending(path: shell.name).path
    let daemon = try listen(at: path)
    defer { close(daemon) }
    shell.socket = try #require(SocketIdentity(path))
    let local = try workspace(saving: [shell], candidates: [legacy.executable])
    defer { local.detach() }
    await local.refresh()
    _ = try FakeZmx("old", version: upgraded ? "1.0.2" : "0.8.1", root: root, daemonAnswers: false)
    local.display(visible: [shell.id], focused: shell.id)
    let check = try #require(local.attachmentChecks[shell.id])
    await check.value
    #expect(local.attachment(for: shell.id) == nil)
    #expect(local.message?.contains("verify") == true)
    let calls = (try? String(contentsOf: root.appending(path: "calls"), encoding: .utf8)) ?? ""
    #expect(!calls.contains(" attach "))
    #expect(calls.contains(" ls ") == !upgraded)
  }

  /// Two installations can share a socket directory. Each tab attaches through the CLI that started it, and a tab
  /// whose CLI is gone is not handed to the other one.
  @Test func theInstallationThatStartedATabAttachesItInASharedDirectory() async throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { cleanUp() }
    let modern = try FakeZmx("new", version: "1.0.2", sockets: "shared", root: root)
    let legacy = try FakeZmx("old", version: "0.8.1", sockets: "shared", root: root)
    var shells: [LocalShell] = []
    var daemons: [Int32] = []
    defer { daemons.forEach { close($0) } }
    let gone = root.appending(path: "gone/zmx").path
    let started: [(String, ZmxProtocol)] = [
      (legacy.executable, .packed081), (modern.executable, .version1), (gone, .version1),
    ]
    for (zmx, version) in started {
      var shell = LocalShell(id: UUID(), folder: root.path, zmx: zmx, zmxProtocol: version)
      let path = modern.sockets.appending(path: shell.name).path
      try daemons.append(listen(at: path))
      shell.socket = try #require(SocketIdentity(path))
      shells.append(shell)
    }
    let local = try workspace(saving: shells, candidates: [modern.executable, legacy.executable])
    defer { local.detach() }
    await local.refresh()
    local.display(visible: [shells[0].id], focused: shells[0].id)
    _ = try await calls(attaching: 1)
    local.display(visible: [shells[1].id], focused: shells[1].id)
    let attaches = try await calls(attaching: 2).filter { $0.command == "attach" }
    #expect(attaches.map(\.zmx) == ["old", "new"])
    local.display(visible: [shells[2].id], focused: shells[2].id)
    #expect(local.hasEnded(shells[2]) && local.attachment(for: shells[2].id) == nil)
  }

  private func workspace(saving shells: [LocalShell], candidates: [String]) throws -> LocalWorkspace {
    let defaults = try #require(UserDefaults(suiteName: domain))
    try defaults.set(JSONEncoder().encode(shells), forKey: "local.sessions")
    return LocalWorkspace(
      defaults: defaults, home: root,
      environment: ["HOME": root.path, "PATH": "/usr/bin:/bin", "TAMOK_DATA_DIR": root.path],
      loginShell: "/bin/sh", zmxCandidates: candidates
    )
  }

  /// One recorded command: the fake's folder name ("old", "new"), the subcommand and `ZMX_DIR`.
  private struct Call: CustomStringConvertible {
    let zmx: String
    let command: String
    let directory: String

    init(_ line: Substring) {
      let fields = line.split(separator: " ").map(String.init)
      zmx = fields.first.map { URL(filePath: $0).deletingLastPathComponent().lastPathComponent } ?? ""
      command = fields.count > 1 ? fields[1] : ""
      directory = fields.count > 2 ? fields[2] : ""
    }

    var description: String {
      "\(zmx) \(command) \(directory)"
    }
  }

  /// Waits until the fakes recorded `count` attaches, and returns every recorded command. The title reader's
  /// `ls` runs beside each attach.
  private func calls(attaching count: Int) async throws -> [Call] {
    let deadline = ContinuousClock.now + Readiness.slowStep
    while true {
      let text = (try? String(contentsOf: root.appending(path: "calls"), encoding: .utf8)) ?? ""
      let calls = text.split(separator: "\n").map(Call.init)
      let attaches = calls.count { $0.command == "attach" }
      if attaches >= count || ContinuousClock.now > deadline {
        try #require(attaches == count, "the fake zmx recorded \(calls)")
        return calls
      }
      try await Task.sleep(for: .milliseconds(20))
    }
  }

  private func listen(at path: String) throws -> Int32 {
    var address = sockaddr_un()
    let bytes = path.utf8
    try #require(bytes.count < MemoryLayout.size(ofValue: address.sun_path))
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    try #require(descriptor >= 0)
    let bound = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    try #require(bound == 0 && Darwin.listen(descriptor, 8) == 0)
    return descriptor
  }

  private func cleanUp() {
    UserDefaults(suiteName: domain)?.removePersistentDomain(forName: domain)
    try? FileManager.default.removeItem(at: root)
  }
}
