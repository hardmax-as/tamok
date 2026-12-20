import Foundation
import TamokClient
import TamokProtocol
@testable import TamokWorkspace
import Testing

/// Both adapters use the same raw PTY witness and responder. The keeper setup host exits
/// before the measured host starts, so its discrete Sends and pairing cannot grant keyboard access.
enum KeyboardFixture {
  nonisolated static var keeper: String? {
    ProcessInfo.processInfo.environment["TAMOK_TEST_KEYBOARD_KEEPER"]
  }

  static var adapter: String {
    keeper == nil ? "zmx" : "keeper"
  }

  /// Keeper rows keep the directory name. Zmx rows also carry the verified terminal instance.
  static func matches(_ sessionID: String, _ name: String) -> Bool {
    keeper == nil ? sessionID.hasPrefix("zmx:" + name + "~") : sessionID == "keeper:" + name
  }

  static func session(_ name: String, in sessionIDs: some Sequence<String>) -> String? {
    sessionIDs.first { matches($0, name) }
  }

  static var matched: Bool {
    ProcessInfo.processInfo.environment["TAMOK_MATCHED_KEYBOARD"] == "1"
  }

  static var columns: Int {
    keeper != nil || matched ? 120 : 40
  }

  static var rows: Int {
    keeper != nil || matched ? 40 : 12
  }

  static var preflight: Bool {
    ProcessInfo.processInfo.environment["TAMOK_KEYBOARD_PREFLIGHT"] == "1"
  }

  static var keyCount: Int {
    if preflight {
      return 4
    }
    return matched ? 1000 : 20
  }

  static func start(_ host: DisposableHost, sockets: URL, device: String? = nil) async throws {
    if keeper != nil {
      try await host.start(keepers: sockets, terminalDevice: device)
    } else {
      try await host.start(zmx: sockets, terminalDevice: device)
    }
  }
}

extension NativeRestoreTests {
  func withKeeperWitnesses(
    _ keeper: String, root: URL, native: Bool, run: () async throws -> Void
  ) async throws {
    let fm = FileManager.default
    let script = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appending(path: "Smoke/interactive_zmx.py")
    var keepers: [Process] = []
    defer {
      for process in keepers where process.isRunning {
        process.terminate()
        process.waitUntilExit()
      }
    }
    for name in ["north", "south"] {
      let directory = root.appending(path: name)
      try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      try fm.copyItem(at: script, to: directory.appending(path: "fixture.py"))
      let child = Process()
      child.executableURL = URL(filePath: keeper)
      child.arguments = ["--managed-shell", "/bin/bash", directory.path]
      child.currentDirectoryURL = directory
      child.environment = [:]
      child.standardOutput = FileHandle.nullDevice
      try child.run()
      keepers.append(child)
    }
    try await prepareKeyboardShells(root: root, native: native)
    try await run()
  }

  private func prepareKeyboardShells(root: URL, native: Bool) async throws {
    let setup = try DisposableHost(binary: URL(filePath: #require(Self.keyboardTestHost)), name: "Setup")
    defer { try? setup.remove() }
    try await setup.start(keepers: root, prepareShell: true)
    let store = HostStore()
    let connection = try await setup.pairedReader(store)
    do {
      for name in ["north", "south"] {
        let id = "keeper:" + name
        let _: Bool = try await wait("disposable shell accepts setup") {
          store.sessions[id]?.capabilities.contains(.sendText) == true ? true : nil
        }
        let start = name == "south" || !native
        let script = "echo $$ $PPID > identities; go() { /usr/bin/python3 fixture.py witness; }" + (start ? "; go" : "")
        try await connection.sendText(script, sessionId: id)
        if start {
          let _: [Int] = try await wait("disposable PTY byte counter ready") { sample(root, name) }
        }
      }
    } catch {
      await connection.stop()
      throw error
    }
    await connection.stop()
  }
}

extension NativeRestoreTests {
  func verifyKeeperReopen(
    _ window: FixtureKeyboardWindow, surface: MacTerminalSurface.KeyboardGrid, link: InteractivePaneConnection,
    host: WorkspaceHost, root: URL
  ) async throws {
    let session = "keeper:south"
    let instance = try #require(host.store.sessions[session]?.terminalInstance)
    try surface.keyDown(with: window.key("a"))
    let final: TerminalGrid = try await wait("ordinary key painted by the PTY") {
      guard let grid = link.grid, grid.vt.range(of: Data(repeating: 97, count: 24)) != nil else { return nil }
      return grid
    }
    surface.show(final, reduceTransparency: true)
    let position = "Cursor row 2, column 16"
    #expect(surface.accessibilityValue() as? String == position)
    let before = try #require(sample(root, "south"))
    #expect(Array(before.suffix(4)) == [40, 120, 32, 1])
    link.detach()
    // Local cancellation and release by the host are asynchronous. Stay detached for a full ticket lifetime.
    try await Task.sleep(for: .seconds(6))
    guard !link.attached, !link.opening, sample(root, "south") == before else {
      throw Failure(step: "detached keeper changed before explicit re-entry")
    }
    link.open(host: host, session: session, instance: instance, pane: UUID()) { true }
    let restored: TerminalGrid = try await wait("same complete grid after explicit re-entry") {
      if !link.opening, !link.attached {
        throw Failure(step: "explicit keeper re-entry: " + link.status)
      }
      return link.attached ? link.grid : nil
    }
    let fresh = MacTerminalSurface.KeyboardGrid()
    fresh.show(restored, reduceTransparency: true)
    #expect(fresh.accessibilityValue() as? String == position)
    let sameGrid = restored == final
    #expect(sameGrid)
    #expect(sample(root, "south") == before)
    #expect(sample(root, "north").map { Array($0.suffix(4)) } == [40, 120, 0, 1])
  }
}

extension NativeRestoreTests {
  func checkKeeperHostReplacement(
    _ server: DisposableHost, controller: String, host: WorkspaceHost, observer: HostStore, root: URL
  ) async throws {
    let target = "keeper:south"
    let old = try #require(host.store.sessions[target]?.terminalInstance)
    let before = try #require(sample(root, "south"))
    let _: Bool = try await wait("phone reads the selected PTY at its own dimensions") {
      guard let screen = observer.screens[target], screen.vt.contains(String(repeating: "a", count: 24)),
            screen.columns == 120, screen.rows == 40 else { return nil }
      return true
    }
    let link = InteractivePaneConnection()
    defer { link.detach() }
    link.open(host: host, session: target, instance: old, pane: UUID()) { true }
    let _: Bool = try await wait("grant before host replacement") { link.attached ? true : nil }
    // Stop the disposable host synchronously with the key still pending on the main actor.
    link.enqueue(Data([3]))
    server.stop()
    try await KeyboardFixture.start(server, sockets: root, device: controller)
    let _: Bool = try await wait("new host issued a new instance and old link closed") {
      guard let fresh = host.store.sessions[target]?.terminalInstance, fresh != old, !link.attached else { return nil }
      return true
    }
    link.open(host: host, session: target, instance: old, pane: UUID()) { true }
    let _: Bool = try await wait("replacement refuses previous instance") {
      !link.opening && !link.attached && link.status.contains("expired") ? true : nil
    }
    #expect(sample(root, "south") == before)
    #expect(sample(root, "north")?[4] == 0)
  }
}
