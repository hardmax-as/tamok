import AppKit
import ApplicationServices
import TamokClient
@testable import TamokWorkspace
import Testing

extension NativeRestoreTests {
  @Test(.reservedDesktop, .enabled(if: ProcessInfo.processInfo.environment["TAMOK_MATCHED_KEYBOARD"] == "1"))
  func fiveMinutePairedKeyboardFootprints() async throws {
    let env = ProcessInfo.processInfo.environment
    let root = URL(filePath: "/private/tmp").appending(path: "memory-" + UUID().uuidString)
    try FileManager.default.createDirectory(
      at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
    )
    defer { try? FileManager.default.removeItem(at: root) }
    let sockets = try keyboardSocketDirectory(root)
    let host = try DisposableHost(binary: URL(filePath: #require(Self.keyboardTestHost)), name: "Private")
    defer { try? host.remove() }
    try await KeyboardFixture.start(host, sockets: sockets)
    let storage = try DisposableWorkspaceKeychain()
    defer { try? storage.remove() }
    let app = try await launch(
      URL(filePath: #require(env["TAMOK_TEST_KEYBOARD_WORKSPACE"])).standardizedFileURL,
      storage.id,
      home: storage.directory
    )
    defer {
      if !app.isTerminated {
        app.forceTerminate()
      }
    }
    let ui = AXUIElementCreateApplication(app.processIdentifier)
    try await pair(address: host.address, code: host.pairingCode(), mode: .temporary, in: ui)
    let device = try #require(host.pairedIDs().first)
    host.stop()
    try await KeyboardFixture.start(host, sockets: sockets, device: device)
    let pid = try #require(host.processID)
    try await footprint("baseline", root: root, app: app, pid: pid)
    try await withKeyboardShells(root: root, native: true) {
      let _: Bool = try await wait("both unopened sessions listed") {
        let labels = elements(ui).map { text($0, "AXDescription") }.filter { $0.contains(", Private (") }
        return ["north", "south"].allSatisfy { name in labels.contains { $0.contains(name) } } ? true : nil
      }
      try await footprint("unopened", root: root, app: app, pid: pid)
      let pane = try await openKeyboardSplit(app)
      try await Task.sleep(for: .seconds(300))
      guard gridHasFocus(pane.grid, in: app) else {
        throw Failure(step: "north lost focus during attached footprint: " + keyboardState(pane.reader))
      }
      try recordFootprint("attached", root: root, app: app, pid: pid)
    }
  }

  private func footprint(_ phase: String, root: URL, app: NSRunningApplication, pid: pid_t) async throws {
    try await Task.sleep(for: .seconds(300))
    try recordFootprint(phase, root: root, app: app, pid: pid)
  }

  private func recordFootprint(_ phase: String, root: URL, app: NSRunningApplication, pid: pid_t) throws {
    let script = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appending(path: "Smoke/keyboard_footprint.py")
    let sampler = Process()
    sampler.executableURL = URL(filePath: "/usr/bin/python3")
    sampler.arguments = [
      script.path,
      phase,
      KeyboardFixture.adapter,
      root.path,
      String(app.processIdentifier),
      String(pid),
    ]
    try sampler.run()
    sampler.waitUntilExit()
    guard sampler.terminationStatus == 0 else { throw Failure(step: "fixture footprint " + phase) }
  }
}

extension NativeRestoreTests {
  /// The same second host supplies 38 listed zmx sessions to both echo runs.
  func withKeyboardLoad(ui: AXUIElement, run: () async throws -> Void) async throws {
    let root = URL(filePath: "/private/tmp").appending(path: "load-" + UUID().uuidString)
    let sockets = root.appending(path: "sockets")
    try FileManager.default.createDirectory(
      at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
    )
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(
      at: sockets, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
    )
    let fixtures = try launchZmxFixtures(root: root, load: true)
    defer {
      if fixtures.isRunning {
        fixtures.terminate()
        fixtures.waitUntilExit()
      }
    }
    let host = try DisposableHost(binary: URL(filePath: #require(Self.keyboardTestHost)), name: "Background")
    defer { try? host.remove() }
    try await host.start(zmx: sockets)
    try await pair(address: host.address, code: host.pairingCode(), mode: .temporary, in: ui)
    let store = HostStore()
    let reader = try await host.pairedReader(store)
    do {
      let _: Bool = try await wait("38 background sessions discovered on the second host") {
        store.sessions.count == 38 ? true : nil
      }
    } catch {
      await reader.stop()
      throw error
    }
    await reader.stop()
    try await run()
  }
}
