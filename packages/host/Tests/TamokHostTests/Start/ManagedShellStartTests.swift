import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct ManagedShellStartTests {
  @Test func startRequiresAnExplicitTrustedInstallation() async throws {
    let root = try privateRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let path = root.path
    try #require(KeeperDirectory(path: path).isAvailable)
    let executable = root.appending(path: "untrusted-keeper")
    try FileManager.default.copyItem(at: URL(filePath: "/usr/bin/true"), to: executable)
    for configuration: KeeperStart? in [nil, KeeperStart(executable: executable.path, shell: "/bin/bash")] {
      let source = KeeperSource(path: path, managedSend: true, start: configuration)
      let world = try await StartWorld.make(catalogPath: path, terminal: source)
      defer { world.cleanup() }
      let place = world.request.place
      let options = try await world.service.options(requestId: "read", repoId: place.repoId, path: place.path)
      #expect(options.managedShell == nil)
      #expect(await world.audit.entries().isEmpty)
      let result = await world.service.start(.shell(place, "/bin/bash"), requestId: "confirm", deviceId: world.device)
      #expect(result.sessionId == nil && result.error?.code == .notSupported)
      #expect(await source.discover().isEmpty)
      #expect(try FileManager.default.contentsOfDirectory(atPath: path) == ["untrusted-keeper"])
    }
  }

  @Test func requestReservationsSurviveInstanceReplacementAndCannotBeReused() throws {
    let root = try privateRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let id = try KeeperStart.reserve(in: root, device: "paired", requestId: "first")
    #expect(id.hasPrefix("s-"))
    #expect(throws: WireError.self) { try KeeperStart.reserve(in: root, device: "paired", requestId: "first") }
    #expect(try KeeperStart.reserve(in: root, device: "another", requestId: "first") != id)
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [".starts"])
  }

  @Test func keeperInheritsHistorySettingsWorktreePathsAndTheUsersLocaleOnly() {
    let host = [
      "TAMOK_KEEPER_HISTORY_ROOT": "/private/history", "TAMOK_KEEPER_HISTORY_BYTES": "65536",
      "TAMOK_WORKTREE_PATH": "/Users/example/repo/wt", "TAMOK_ROOT_PATH": "/Users/example/repo",
      "LANG": "nb_NO.UTF-8", "LC_CTYPE": "UTF-8", "LC_ALL": "nb_NO.UTF-8", "ZDOTDIR": "/Users/example/.config/zsh",
      "TAMOK_KEEPER_DIRECTORY": "/private/keepers", "TAMOK_KEEPER_MANAGED_SEND": "1", "TAMOK_DATA_DIR": "/data",
      "PATH": "/usr/bin:/bin", "HOME": "/Users/example", "XPC_SERVICE_NAME": "com.hardmax.tamok-host",
      "ZMX_SESSION": "supa-1", "SSH_AUTH_SOCK": "/tmp/agent",
    ]
    #expect(KeeperStart.keeperEnvironment(host) == [
      "TAMOK_KEEPER_HISTORY_ROOT": "/private/history", "TAMOK_KEEPER_HISTORY_BYTES": "65536",
      "TAMOK_WORKTREE_PATH": "/Users/example/repo/wt", "TAMOK_ROOT_PATH": "/Users/example/repo",
      "LANG": "nb_NO.UTF-8", "LC_CTYPE": "UTF-8", "LC_ALL": "nb_NO.UTF-8", "ZDOTDIR": "/Users/example/.config/zsh",
      "MallocMaxMagazines": "1", "MallocSpaceEfficient": "1", "LIBDISPATCH_CONTINUATION_ALLOCATOR": "0",
    ])
  }

  @Test func keeperRunsTheAllocatorWithItsOwnSettingsWhateverTheHostRunsWith() {
    let host = [
      "MallocSpaceEfficient": "0", "MallocMaxMagazines": "8", "MallocStackLogging": "1", "MallocNanoZone": "1",
      "LIBDISPATCH_CONTINUATION_ALLOCATOR": "1", "LIBDISPATCH_STRICT": "1",
    ]
    #expect(KeeperStart.keeperEnvironment(host) == KeeperStart.allocatorSettings)
    #expect(KeeperStart.allocatorSettings == [
      "MallocMaxMagazines": "1", "MallocSpaceEfficient": "1", "LIBDISPATCH_CONTINUATION_ALLOCATOR": "0",
    ])
  }

  private func privateRoot() throws -> URL {
    #if os(macOS)
      let tmpRoot = "/private/tmp"
    #else
      let tmpRoot = "/tmp"
    #endif
    let root = URL(filePath: tmpRoot).appending(path: "ks-" + UUID().uuidString.prefix(12))
    try FileManager.default.createDirectory(
      at: root,
      withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700]
    )
    return root
  }
}
