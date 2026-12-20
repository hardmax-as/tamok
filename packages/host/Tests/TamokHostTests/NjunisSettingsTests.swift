import Foundation
@testable import TamokHost
import Testing

/// Njunis is an optional integration: off unless the user turns it on.
@Suite(.timeLimit(.minutes(5)))
struct NjunisSettingsTests {
  func loadConfig(_ json: String?) throws -> HostConfig {
    let directory = FileManager.default.temporaryDirectory.appending(path: "tamok-njunis-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    if let json {
      try Data(json.utf8).write(to: directory.appending(path: "config.json"))
    }
    return try HostConfig.load(environment: ["TAMOK_DATA_DIR": directory.path])
  }

  @Test func njunisIsOffUnlessTurnedOn() throws {
    #expect(try loadConfig(nil).njunis == nil)
    #expect(try loadConfig(#"{"port": 47801}"#).njunis == nil)
    #expect(try loadConfig(#"{"njunis": {"enabled": false}}"#).njunis == nil)
  }

  @Test func disabledNjunisDoesNotCreateAClientForPlanUsage() throws {
    let config = try loadConfig(#"{"njunis":{"enabled":false}}"#)
    #expect(SourceRegistration.njunisClient(fixtures: false, settings: config.njunis) == nil)
  }

  @Test func enabledNjunisKeepsItsOverrides() throws {
    let on = try #require(try loadConfig(#"{"njunis": {"enabled": true}}"#).njunis)
    #expect(on.port == nil)
    #expect(on.tokenPath == nil)
    let custom = try #require(try loadConfig(#"{"njunis": {"enabled": true, "port": 41999, "tokenPath": "/tmp/t"}}"#)
      .njunis)
    #expect(custom.port == 41999)
    #expect(custom.tokenPath == "/tmp/t")
  }

  @Test func earningsSourceExistsOnlyWhenNjunisIsOnOrInFixtureMode() throws {
    let off = try loadConfig(nil)
    #expect(SourceRegistration.earnings(config: off, fixtures: false) == nil)
    #expect(SourceRegistration.earnings(config: off, fixtures: true) != nil)
    let on = try loadConfig(#"{"njunis": {"enabled": true}}"#)
    #expect(SourceRegistration.earnings(config: on, fixtures: false) != nil)
  }

  @Test func integrationsCommandTurnsNjunisOnAndOffWithoutTouchingOtherSettings() throws {
    #expect(try TamokCommandLine.parse(["integrations", "njunis", "enable"]) == .njunis(.enable))
    #expect(try TamokCommandLine.parse(["integrations", "njunis", "status"]) == .njunis(.status))
    let directory = FileManager.default.temporaryDirectory.appending(path: "tamok-njunis-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data(#"{"port": 47801, "pushEnabled": true}"#.utf8).write(to: directory.appending(path: "config.json"))
    let environment = ["TAMOK_DATA_DIR": directory.path]
    try TamokCommandLine.setNjunis(enabled: true, environment: environment)
    let on = try HostConfig.load(environment: environment)
    #expect(on.njunis != nil)
    #expect(on.port == 47801)
    #expect(on.pushEnabled)
    try TamokCommandLine.setNjunis(enabled: false, environment: environment)
    #expect(try HostConfig.load(environment: environment).njunis == nil)
  }
}
