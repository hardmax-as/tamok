import Foundation
@testable import TamokHost
import Testing

@Suite("KeeperCloseProcessVerification")
struct KeeperCloseProcessVerificationTests {
  #if os(macOS)
    @Test("isOwnedKeeperProcess verifies a keeper binary even after its bundle is replaced on disk")
    func verifiesKeeperAfterBinaryUnlinked() throws {
      let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("tamok-keeper-unlink-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: tempDir) }

      let keeperCopy = tempDir.appendingPathComponent("tamok-keeper")
      try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: keeperCopy)

      let process = Process()
      process.executableURL = keeperCopy
      process.arguments = ["30"]
      try process.run()
      defer {
        process.terminate()
        process.waitUntilExit()
      }

      #expect(RostaSession.isOwnedKeeperProcess(pid: process.processIdentifier))

      // Simulate Sparkle replacing the app bundle while the keeper stays alive.
      try FileManager.default.removeItem(at: keeperCopy)
      #expect(PlatformProcess.procPidPath(pid: process.processIdentifier) == nil)
      #expect(PlatformProcess.procArgsExecutablePath(pid: process.processIdentifier)?
        .hasSuffix("/tamok-keeper") == true)
      #expect(RostaSession.isOwnedKeeperProcess(pid: process.processIdentifier))
    }

    @Test("isOwnedKeeperProcess refuses an unrelated unlinked process")
    func refusesNonKeeperAfterBinaryUnlinked() throws {
      let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("tamok-other-unlink-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: tempDir) }

      let otherCopy = tempDir.appendingPathComponent("not-a-keeper")
      try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: otherCopy)

      let process = Process()
      process.executableURL = otherCopy
      process.arguments = ["30"]
      try process.run()
      defer {
        process.terminate()
        process.waitUntilExit()
      }

      #expect(!RostaSession.isOwnedKeeperProcess(pid: process.processIdentifier))
      try FileManager.default.removeItem(at: otherCopy)
      #expect(!RostaSession.isOwnedKeeperProcess(pid: process.processIdentifier))
    }
  #endif
}
