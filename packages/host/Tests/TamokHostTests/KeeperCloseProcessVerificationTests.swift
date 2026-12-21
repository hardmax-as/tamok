import Foundation
@testable import TamokHost
import Testing

@Suite("KeeperCloseProcessVerification")
struct KeeperCloseProcessVerificationTests {
  #if os(macOS)
    @Test("isOwnedKeeperProcess verifies a keeper binary even after its bundle is replaced on disk")
    func verifiesKeeperAfterBinaryUnlinked() async throws {
      let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("tamok-keeper-unlink-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: tempDir) }

      let (process, keeperCopy) = try await Self.runningSleepCopy(named: "tamok-keeper", in: tempDir)
      defer { stopFixture(process) }

      #expect(RostaSession.isOwnedKeeperProcess(pid: process.processIdentifier))

      // Simulate Sparkle replacing the app bundle while the keeper stays alive.
      try FileManager.default.removeItem(at: keeperCopy)
      #expect(PlatformProcess.procPidPath(pid: process.processIdentifier) == nil)
      #expect(PlatformProcess.procArgsExecutablePath(pid: process.processIdentifier)?
        .hasSuffix("/tamok-keeper") == true)
      #expect(RostaSession.isOwnedKeeperProcess(pid: process.processIdentifier))
    }

    @Test("isOwnedKeeperProcess refuses an unrelated unlinked process")
    func refusesNonKeeperAfterBinaryUnlinked() async throws {
      let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("tamok-other-unlink-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: tempDir) }

      let (process, otherCopy) = try await Self.runningSleepCopy(named: "not-a-keeper", in: tempDir)
      defer { stopFixture(process) }

      #expect(!RostaSession.isOwnedKeeperProcess(pid: process.processIdentifier))
      try FileManager.default.removeItem(at: otherCopy)
      // Alive with its file unlinked, so the refusal is about its name.
      #expect(PlatformProcess.procArgsExecutablePath(pid: process.processIdentifier)?
        .hasSuffix("/not-a-keeper") == true)
      #expect(!RostaSession.isOwnedKeeperProcess(pid: process.processIdentifier))
    }

    /// `sleep 30` from a copy of `/bin/sleep` that survives the deletion of its file (macOS 27.2). The copy is signed
    /// ad hoc, because AMFI kills a copied platform binary outside the system volume, and runs once to the end first,
    /// because deleting a new binary while its first-launch assessment is pending gets the process SIGKILLed.
    private static func runningSleepCopy(named name: String, in directory: URL) async throws -> (Process, URL) {
      let copy = directory.appendingPathComponent(name)
      try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: copy)
      let runner = ProcessCommandRunner()
      let sign = CommandRequest("/usr/bin/codesign", ["--force", "--sign", "-", copy.path], timeout: .seconds(30))
      try #require(await runner.run(sign).status == 0)
      try #require(await runner.run(CommandRequest(copy.path, ["0"], timeout: .seconds(30))).status == 0)
      let process = Process()
      process.executableURL = copy
      process.arguments = ["30"]
      try process.run()
      return (process, copy)
    }
  #endif
}
