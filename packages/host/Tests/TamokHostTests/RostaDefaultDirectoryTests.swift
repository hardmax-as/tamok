import Foundation
@testable import TamokHost
import Testing

@Suite(.timeLimit(.minutes(5)))
struct RostaDefaultDirectoryTests {
  @Test func tamokHostParsesAndDispatchesRostaSubcommand() async throws {
    #expect(try TamokCommandLine.parse(["rosta", "ls"]) == .rosta(["ls"]))
    #expect(try TamokCommandLine.parse(["rosta", "attach", "r-0123456789"]) == .rosta(["attach", "r-0123456789"]))
    #expect(try TamokCommandLine.parse(["rosta", "history", "r-0123456789"]) == .rosta(["history", "r-0123456789"]))
    #expect(try TamokCommandLine.parse(["rosta", "--help"]) == .rosta(["--help"]))
    #expect(await TamokCommandLine.run(["rosta", "--help"]) == 0)
    #expect(await TamokCommandLine.run(["rosta", "bogus"]) == 64)
  }

  @Test func rostaCommandLineDefaultsToDataDirectoryRostaWhenPresent() throws {
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(
      "rosta-default-" + UUID().uuidString,
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temp) }

    let env = ["TAMOK_DATA_DIR": temp.path]
    // Before `<dataDir>/rosta` exists, default resolution returns nil.
    #expect(RostaCommandLine.resolveDirectory(environment: env, executable: nil) == nil)

    // Once `<dataDir>/rosta` exists, it is selected automatically.
    let rostaDir = temp.appendingPathComponent("rosta", isDirectory: true)
    try FileManager.default.createDirectory(at: rostaDir, withIntermediateDirectories: false)
    #expect(RostaCommandLine.resolveDirectory(environment: env, executable: nil) == rostaDir.path)

    // Explicit `TAMOK_KEEPER_DIRECTORY` and `TAMOK_KEEPER_ONLY_DIRECTORY` override the default.
    let explicitEnv = env.merging(["TAMOK_KEEPER_DIRECTORY": "/private/tmp/explicit-rosta"]) { _, new in new }
    #expect(RostaCommandLine
      .resolveDirectory(environment: explicitEnv, executable: nil) == "/private/tmp/explicit-rosta")

    let onlyEnv = explicitEnv.merging(["TAMOK_KEEPER_ONLY_DIRECTORY": "/private/tmp/only-rosta"]) { _, new in new }
    #expect(RostaCommandLine.resolveDirectory(environment: onlyEnv, executable: nil) == "/private/tmp/only-rosta")
  }

  @Test func hostConfigAutoEnablesRostaForVerifiedKeeperAndHonorsDisableFlag() throws {
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(
      "host-config-rosta-" + UUID().uuidString,
      isDirectory: true
    )
    try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temp) }

    let expectedRosta = temp.appendingPathComponent("rosta", isDirectory: true).path
    let fakeHost = temp.appendingPathComponent("bin/tamok-host")
    let siblingKeeper = temp.appendingPathComponent("bin/tamok-keeper")
    let homeKeeper = temp.appendingPathComponent(".local/bin/tamok-keeper")

    // Empty synthetic environment with no verified keeper keeps keeper == nil (test determinism).
    let none = try HostConfig.load(
      environment: ["TAMOK_DATA_DIR": temp.path],
      executable: fakeHost,
      isVerifiedKeeper: { _ in false }
    )
    #expect(none.keeper == nil)

    // Verified keeper next to `tamok-host` auto-enables Rosta at `<dataDir>/rosta`.
    let fromSibling = try HostConfig.load(
      environment: ["TAMOK_DATA_DIR": temp.path],
      executable: fakeHost,
      isVerifiedKeeper: { $0 == siblingKeeper.path }
    )
    #expect(fromSibling.keeper?.directory == expectedRosta)
    #expect(fromSibling.keeper?.only == false)

    // Verified keeper at `$HOME/.local/bin/tamok-keeper` also auto-enables Rosta at `<dataDir>/rosta`.
    let fromHome = try HostConfig.load(
      environment: ["TAMOK_DATA_DIR": temp.path, "HOME": temp.path],
      executable: fakeHost,
      isVerifiedKeeper: { $0 == homeKeeper.path }
    )
    #expect(fromHome.keeper?.directory == expectedRosta)
    #expect(fromHome.keeper?.only == false)

    // `TAMOK_KEEPER_DISABLE=1` explicitly disables auto-discovery.
    let disabled = try HostConfig.load(
      environment: ["TAMOK_DATA_DIR": temp.path, "HOME": temp.path, "TAMOK_KEEPER_DISABLE": "1"],
      executable: fakeHost,
      isVerifiedKeeper: { $0 == siblingKeeper.path || $0 == homeKeeper.path }
    )
    #expect(disabled.keeper == nil)

    // Explicit `TAMOK_KEEPER_DIRECTORY` continues to take precedence.
    let explicit = try HostConfig.load(
      environment: [
        "TAMOK_DATA_DIR": temp.path,
        "TAMOK_KEEPER_DIRECTORY": "/private/tmp/custom-keeper",
      ],
      executable: fakeHost,
      isVerifiedKeeper: { $0 == siblingKeeper.path }
    )
    #expect(explicit.keeper?.directory == "/private/tmp/custom-keeper")
    #expect(explicit.keeper?.only == false)
  }
}
