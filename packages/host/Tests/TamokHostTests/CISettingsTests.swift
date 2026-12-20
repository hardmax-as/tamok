import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

@Suite(.timeLimit(.minutes(5)))
struct CISettingsTests {
  @Test(arguments: [true, false], [true, false])
  func ciPushAndManagedSendRemainIndependent(pushCI: Bool, managedSend: Bool) throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try JSONEncoder().encode(["pushCI": pushCI]).write(to: directory.appending(path: "config.json"))
    var environment = [
      "TAMOK_DATA_DIR": directory.path,
      "TAMOK_KEEPER_DIRECTORY": directory.appending(path: "keepers").path,
    ]
    if managedSend {
      environment["TAMOK_KEEPER_MANAGED_SEND"] = "1"
    }
    let config = try HostConfig.load(environment: environment)
    #expect(config.pushCI == pushCI)
    #expect(config.keeper?.managedSend == managedSend)
  }

  @Test func phoneReadsAndWritesCISettingWithoutRestart() async throws {
    let host = try await TestHost.start()
    defer { Task { await host.stop() } }
    let (client, _) = try await settingsClient(host)
    defer { client.close() }
    let initial = try await settingsRequest(client, .readSettings(requestId: "read-ci"))
    #expect(initial.pushCI == true)
    let saved = try await settingsRequest(client, .updateSettings(requestId: "write-ci", changes: [
      SettingChange(key: HostSettingKey.pushCI, value: .bool(false)),
    ]))
    #expect(saved.pushCI == false)
    #expect(saved.restartPending.isEmpty)
    #expect(await host.runtime.settings?.live.pushCI == false)
    let loaded = try HostConfig.load(environment: ["TAMOK_DATA_DIR": host.runtime.config.dataDirectory.path])
    #expect(!loaded.pushCI)
    #expect(await host.runtime.audit.entries().last?.detail == "pushCI=false")
  }
}
