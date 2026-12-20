import Foundation
@testable import TamokHost
import TamokProtocol
import Testing

/// The host's keeper monitor against a Zig keeper whose watch check goes wrong.
@Suite(.timeLimit(.minutes(5)), .enabled(if: ProcessInfo.processInfo.environment["TAMOK_TEST_KEEPER"] != nil))
struct KeeperWatchCheckTests {
  /// TAM-145: the copy of the keeper that checks a watch's peer never answers. The keeper answers that watch for
  /// reading only, soon enough for the monitor's first-row deadline, so the session is listed.
  @Test func stalledWatchCheckListsTheSessionForReading() async throws {
    let binary = try #require(ProcessInfo.processInfo.environment["TAMOK_TEST_KEEPER"])
    let root = try keeperScratch()
    defer { try? FileManager.default.removeItem(at: root) }
    let copy = root.appending(path: "keeper")
    try FileManager.default.copyItem(atPath: binary, toPath: copy.path)
    let dir = root.appending(path: "keepers")
    let shell = dir.appending(path: "demo")
    try SecureFile.ensureDirectory(dir)
    try SecureFile.ensureDirectory(shell)
    let keeper = Process()
    keeper.executableURL = copy
    keeper.arguments = ["--managed-shell"]
    keeper.currentDirectoryURL = shell
    try keeper.run()
    defer { stopFixture(keeper) }
    let path = dir.path
    try await eventually(timeout: .seconds(10)) { KeeperDirectory(path: path).endpoints()["demo"] != nil }
    // The check starts the program at the keeper's path. Put one there that never answers.
    let stalled = root.appending(path: "stalled")
    try Data("#!/bin/sh\nexec /bin/sleep 60\n".utf8).write(to: stalled)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stalled.path)
    try #require(rename(stalled.path, copy.path) == 0)
    var monitor = KeeperMonitor(directory: KeeperDirectory(path: path), keyboard: true)
    let deadline = ContinuousClock.now + .seconds(12)
    var listed: SessionSummary?
    while listed == nil, ContinuousClock.now < deadline {
      listed = monitor.pollSessions().first
    }
    let row = try #require(listed)
    #expect(row.capabilities.contains(.readScreen))
    #expect(row.capabilities.isDisjoint(with: [.sendKeys, .sendText, .resize]))
    #expect(row.terminalInstance == nil)
  }
}
