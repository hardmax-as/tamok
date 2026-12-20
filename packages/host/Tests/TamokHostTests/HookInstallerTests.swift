import Foundation
@testable import TamokHost
import Testing

/// Every test works on a temp copy of a fixture. The real `~/.claude/settings.json` and
/// `~/.codex/hooks.json` are never touched.
@Suite(.timeLimit(.minutes(5)))
struct HookInstallerTests {
  static let date = Date(timeIntervalSince1970: 1_795_800_000)

  func copy(_ fixture: String, to temp: TempDirectory, as name: String) throws -> URL {
    try temp.write(name, Fixture.data(fixture))
  }

  @Test func orderedJSONRoundTripsCanonicalFilesByteForByte() throws {
    let original = try Fixture.data("synthetic/hooks/claude-settings.json")
    let parsed = try OrderedJSON.parse(original)
    #expect(Data((parsed.serialized() + "\n").utf8) == original)
    #expect(parsed["statusLine"]?["command"]?.stringValue?.hasPrefix("printf 'æøå") == true)
    #expect(throws: OrderedJSON.ParseError.self) { try OrderedJSON.parse(Data("{\"a\": }".utf8)) }
    #expect(throws: OrderedJSON.ParseError.self) { try OrderedJSON.parse(Data("{} trailing".utf8)) }
  }

  @Test func claudeInstallAddsHooksAndUninstallRestoresTheOriginalBytes() throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let file = try copy("synthetic/hooks/claude-settings.json", to: temp, as: "settings.json")
    let original = try Data(contentsOf: file)
    let installer = ClaudeHookInstaller(
      settingsPath: file.path,
      executablePath: "/fixture/tamok-host",
      socketPath: "/fixture/41921"
    )

    let outcome = try installer.install(now: Self.date)
    guard case let .written(backup?) = outcome else {
      Issue.record("expected a write with backup, got \(outcome)")
      return
    }
    #expect(try Data(contentsOf: URL(fileURLWithPath: backup)) == original)
    #expect(backup.hasSuffix(".tamok-backup-" + backupStamp(Self.date)))

    let settings = try #require(try JSONTest.object(Data(contentsOf: file)))
    let hooks = try #require(settings["hooks"] as? [String: Any])
    let permission = try #require(hooks["PermissionRequest"] as? [[String: Any]])
    #expect(permission.count == 2, "Orca's PermissionRequest group stays, Tamok's is appended")
    let handler = try #require((permission[1]["hooks"] as? [[String: Any]])?.first)
    #expect(handler["type"] as? String == "command")
    #expect(handler["command"] as? String ==
      "'/fixture/tamok-host' hook claude PermissionRequest --socket '/fixture/41921'")
    #expect(handler["timeout"] as? Int == 560)
    #expect(handler["onFailure"] == nil, "never onFailure: block on PermissionRequest")
    for event in ClaudeHookInstaller.eventHooks {
      let groups = try #require(hooks[event] as? [[String: Any]], "missing \(event)")
      let commands = groups.flatMap { $0["hooks"] as? [[String: Any]] ?? [] }.compactMap { $0["command"] as? String }
      #expect(commands.contains("'/fixture/tamok-host' hook claude \(event) --socket '/fixture/41921'"))
    }
    // njunis's hook is still there.
    let sessionStart = try #require(hooks["SessionStart"] as? [[String: Any]])
    #expect(sessionStart.count == 3)
    #expect(settings["note"] as? String == "blåbær ✳")
    let expected = (["PermissionRequest"] + ClaudeHookInstaller.eventHooks).sorted()
    #expect(try installer.installedEvents().sorted() == expected)

    // Idempotent: a second install does not touch the file.
    let afterInstall = try Data(contentsOf: file)
    #expect(try installer.install(now: Self.date) == .unchanged)
    #expect(try Data(contentsOf: file) == afterInstall)

    // Uninstall gives back exactly the original bytes.
    #expect(try installer.uninstall(now: Self.date.addingTimeInterval(1)) != .unchanged)
    #expect(try Data(contentsOf: file) == original)
    #expect(try installer.uninstall(now: Self.date) == .unchanged)
  }

  @Test func migratesLegacyHTTPHandlersWithoutChangingOtherHooks() throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let file = try temp.write("settings.json", #"""
    {"hooks":{"PermissionRequest":[{"hooks":[
      {"type":"http","url":"http://127.0.0.1:41921/hooks/claude/permission-request"},
      {"type":"command","command":"echo tamok-host hook claude is mentioned here"}
    ]}]}}
    """#)
    let installer = ClaudeHookInstaller(
      settingsPath: file.path,
      executablePath: "/fixture/custom-host",
      socketPath: "/fixture/h"
    )
    #expect(try installer.plan(install: true).changes)
    _ = try installer.install()
    let updated = try String(contentsOf: file, encoding: .utf8)
    #expect(!updated.contains("http://") && updated.contains("hook claude PermissionRequest --socket"))
    #expect(updated.contains("echo tamok-host hook claude is mentioned here"))
    #expect(try installer.install() == .unchanged)
  }

  @Test func claudeReinstallOnANewSocketReplacesTheOldEntries() throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let file = try copy("synthetic/hooks/claude-settings.json", to: temp, as: "settings.json")
    let original = try Data(contentsOf: file)
    try ClaudeHookInstaller(
      settingsPath: file.path,
      executablePath: "/fixture/tamok-host",
      socketPath: "/fixture/41921"
    ).install(now: Self.date)
    try ClaudeHookInstaller(
      settingsPath: file.path,
      executablePath: "/fixture/tamok-host",
      socketPath: "/fixture/50000"
    ).install(now: Self.date.addingTimeInterval(5))
    let text = try String(contentsOf: file, encoding: .utf8)
    #expect(!text.contains("41921"))
    #expect(text.components(separatedBy: "hook claude PermissionRequest --socket '/fixture/50000'").count == 2)
    try ClaudeHookInstaller(settingsPath: file.path, executablePath: "/fixture/tamok-host", socketPath: "/fixture/1")
      .uninstall(now: Self.date.addingTimeInterval(9))
    #expect(try Data(contentsOf: file) == original)
  }

  @Test func claudeInstallCreatesAMissingFileWithoutBackup() throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let path = temp.url.appending(path: "settings.json").path
    let installer = ClaudeHookInstaller(
      settingsPath: path,
      executablePath: "/fixture/tamok-host",
      socketPath: "/fixture/41921"
    )
    #expect(try installer.install(now: Self.date) == .written(backupPath: nil))
    #expect(try installer.installedEvents().contains("UserPromptSubmit"))
    #expect(try installer.uninstall(now: Self.date) != .unchanged)
    #expect(try String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8) == "{}\n")
  }

  @Test func refusesFilesThatAreNotJSONObjects() throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let broken = try temp.write("settings.json", "{ not json")
    #expect(throws: HookInstallError.unreadable("settings.json")) {
      try ClaudeHookInstaller(
        settingsPath: broken.path,
        executablePath: "/fixture/tamok-host",
        socketPath: "/fixture/1"
      ).install(now: Self.date)
    }
    #expect(try String(contentsOf: broken, encoding: .utf8) == "{ not json")
    let array = try temp.write("array.json", "[]")
    #expect(throws: HookInstallError.notAnObject) {
      try ClaudeHookInstaller(settingsPath: array.path, executablePath: "/fixture/tamok-host", socketPath: "/fixture/1")
        .install(now: Self.date)
    }
  }

  @Test func writesThroughSymlinksAndKeepsPermissions() throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let target = try copy("synthetic/hooks/claude-settings.json", to: temp, as: "dotfiles/settings.json")
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
    let link = temp.url.appending(path: "settings-link.json")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    try ClaudeHookInstaller(
      settingsPath: link.path,
      executablePath: "/fixture/tamok-host",
      socketPath: "/fixture/41921"
    ).install(now: Self.date)
    let attributes = try FileManager.default.attributesOfItem(atPath: link.path)
    #expect(attributes[.type] as? FileAttributeType == .typeSymbolicLink)
    let permissions = try FileManager.default.attributesOfItem(atPath: target.path)[.posixPermissions] as? Int
    #expect(permissions == 0o600)
    #expect(try String(contentsOf: target, encoding: .utf8).contains("hook claude PermissionRequest"))
  }

  @Test func codexInstallAndUninstall() throws {
    let temp = try TempDirectory()
    defer { temp.cleanup() }
    let file = try copy("synthetic/hooks/codex-hooks.json", to: temp, as: "hooks.json")
    let original = try Data(contentsOf: file)
    let installer = CodexHookInstaller(
      hooksPath: file.path, executablePath: "/Users/example/Tamok's bin/tamok-host", socketPath: "/fixture/h"
    )
    #expect(try installer.install(now: Self.date) != .unchanged)
    let hooks = try #require(try JSONTest.object(Data(contentsOf: file))?["hooks"] as? [String: Any])
    let permission = try #require(hooks["PermissionRequest"] as? [[String: Any]])
    #expect(permission.count == 2)
    let handler = try #require((permission[1]["hooks"] as? [[String: Any]])?.first)
    #expect(handler["type"] as? String == "command")
    #expect(handler["command"] as? String ==
      "'/Users/example/Tamok'\\''s bin/tamok-host' hook codex PermissionRequest --socket '/fixture/h'")
    #expect(handler["timeout"] as? Int == 560)
    #expect(hooks["Interrupt"] != nil)
    #expect(try installer.install(now: Self.date) == .unchanged)
    #expect(try installer.uninstall(now: Self.date) != .unchanged)
    #expect(try Data(contentsOf: file) == original)
  }

  @Test func tamokEntriesAreRecognisedOnlyByTheirOwnURLsAndCommands() {
    #expect(ClaudeHookInstaller.isTamokURL("http://127.0.0.1:41921/hooks/claude/event"))
    #expect(ClaudeHookInstaller.isTamokURL("http://127.0.0.1:1/hooks/claude/permission-request"))
    #expect(!ClaudeHookInstaller.isTamokURL("http://127.0.0.1:41920/hooks/claude"), "njunis's hook")
    #expect(!ClaudeHookInstaller.isTamokURL("http://example.com:41921/hooks/claude/event"))
    #expect(CodexHookInstaller.isTamokCommand("'/opt/tamok-host' hook codex Stop --port 1"))
    #expect(!CodexHookInstaller.isTamokCommand("/bin/sh ~/.orca/agent-hooks/codex-hook.sh Stop"))
  }

  func backupStamp(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    return formatter.string(from: date)
  }
}
