import Foundation
@testable import TamokHost
import Testing

extension CodexTUIChatTests {
  /// Opt in with scripts/e2e codex-chat and a test simulator. The app pairs to a real host
  /// backed by synthetic agent files, process metadata and a recording zmx peer.
  @Test(.enabled(if: ProcessInfo.processInfo.environment["TAMOK_CODEX_CHAT_E2E"] == "1"))
  func iphoneComposerWritesOnlyToItsVerifiedTerminal() async throws {
    let world = try World()
    defer { world.home.cleanup() }
    let row = try await world.open()
    let env = ProcessInfo.processInfo.environment
    let udid = try #require(env["TAMOK_SIM_ID"].flatMap(UUID.init(uuidString:)))
    let code = String(UUID().uuidString.prefix(8))
    let host = try await TestHost.start(fixtureCode: code)
    do {
      await host.runtime.register([world.source])
      await host.runtime.registry.refreshAll()
      let root = URL(filePath: #filePath + "/../../../../../").standardizedFileURL
      let project = root.appending(path: "apps/ios/Tamok.xcodeproj")
      let result = try await ProcessCommandRunner().run(CommandRequest(
        "/usr/bin/xcodebuild", [
          "test", "-quiet", "-jobs", "2", "-project", project.path, "-scheme", "Tamok",
          "-destination", "platform=iOS Simulator,id=\(udid)", "-parallel-testing-enabled", "NO",
          "-derivedDataPath", env["TAMOK_DERIVED"] ?? world.home.temp.url.appending(path: "DerivedData").path,
          "-skipPackagePluginValidation", "-only-testing:TamokTests/VerifiedCodexChatTests",
          "-only-testing:TamokUITests/FixtureHostE2EUITests/testVerifiedCodexChatSendsFromTheInbox",
        ], timeout: .seconds(600), maxOutputBytes: 256 * 1024, environment: [
          "TEST_RUNNER_TAMOK_E2E_HOST": host.base.absoluteString, "TEST_RUNNER_TAMOK_E2E_CODE": code,
          "TEST_RUNNER_TAMOK_E2E_CODEX_ROW": row.id,
        ]
      ))
      #expect(result.status == 0, "\(result.stdoutString) \(lossyUTF8(result.stderr))")
      #expect(world.transport.writes == [
        PtyWrite(target: "supa-codex", bytes: "\u{1B}[200~Fixture reply\u{1B}[201~"),
        PtyWrite(target: "supa-codex", bytes: "\r"),
      ])
      await host.stop()
    } catch {
      await host.stop()
      throw error
    }
  }
}
